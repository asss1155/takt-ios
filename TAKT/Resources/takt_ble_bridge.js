(function () {
  if (window.__TAKT_BLE_BRIDGE_INSTALLED__) return;
  window.__TAKT_BLE_BRIDGE_INSTALLED__ = true;
  window.__TAKT_NATIVE_IOS__ = true;

  const UUID_BASE = '-0000-1000-8000-00805f9b34fb';

  function normalizeUuid(id) {
    if (typeof id === 'number') {
      return '0000' + id.toString(16).padStart(4, '0') + UUID_BASE;
    }
    const s = String(id || '').trim().toLowerCase();
    if (/^[0-9a-f]{4}$/.test(s)) return '0000' + s + UUID_BASE;
    if (/^[0-9a-f]{8}$/.test(s)) return s + UUID_BASE;
    return s;
  }

  if (typeof window.BluetoothUUID === 'undefined') {
    window.BluetoothUUID = {
      canonicalUUID(alias) { return normalizeUuid(alias); },
      getService(name) { return normalizeUuid(name); },
      getCharacteristic(name) { return normalizeUuid(name); },
      getDescriptor(name) { return normalizeUuid(name); },
    };
  }

  function makeBleError(name, message, code) {
    const errName = name || 'Error';
    const errMsg = message || '藍牙操作失敗';
    let err;
    try {
      if (typeof DOMException === 'function' && errName !== 'Error') {
        err = new DOMException(errMsg, errName);
      } else {
        err = new Error(errMsg);
        err.name = errName;
      }
    } catch (_) {
      err = new Error(errMsg);
      err.name = errName;
    }
    if (code !== undefined && code !== null) {
      try { err.bleCode = code; } catch (_) {}
    }
    return err;
  }

  function toBase64(input) {
    let bytes;
    if (input instanceof Uint8Array) {
      bytes = input;
    } else if (input instanceof ArrayBuffer) {
      bytes = new Uint8Array(input);
    } else if (ArrayBuffer.isView(input)) {
      bytes = new Uint8Array(input.buffer, input.byteOffset, input.byteLength);
    } else {
      throw makeBleError('TypeError', '藍牙寫入資料格式不正確');
    }
    let bin = '';
    for (let i = 0; i < bytes.length; i++) {
      bin += String.fromCharCode(bytes[i]);
    }
    return btoa(bin);
  }

  function fromBase64(b64) {
    const bin = atob(b64 || '');
    const bytes = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) {
      bytes[i] = bin.charCodeAt(i);
    }
    return new DataView(bytes.buffer);
  }

  class MiniEventTarget {
    constructor() {
      this._listeners = new Map();
    }
    addEventListener(type, fn) {
      if (typeof fn !== 'function') return;
      let set = this._listeners.get(type);
      if (!set) {
        set = new Set();
        this._listeners.set(type, set);
      }
      set.add(fn);
    }
    removeEventListener(type, fn) {
      const set = this._listeners.get(type);
      if (set) set.delete(fn);
    }
    dispatchEvent(ev) {
      const set = this._listeners.get(ev.type);
      if (!set) return true;
      for (const fn of Array.from(set)) {
        try { fn.call(this, ev); } catch (e) { console.error('[TAKT BLE event error]', e); }
      }
      return true;
    }
  }

  let nextReqId = 1;
  const pending = new Map();
  const deviceRegistry = new Map();

  function postNative(action, payload) {
    const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.taktBle;
    if (!handler || typeof handler.postMessage !== 'function') {
      return Promise.reject(makeBleError('NotSupportedError', '原生藍牙橋接尚未就緒'));
    }
    const reqId = nextReqId++;
    return new Promise((resolve, reject) => {
      pending.set(reqId, { resolve, reject });
      try {
        handler.postMessage({ reqId, action, payload: payload || {} });
      } catch (e) {
        pending.delete(reqId);
        reject(makeBleError('OperationError', String(e && e.message || e)));
      }
    });
  }

  window.__taktBleResolve = function (reqId, data) {
    const p = pending.get(reqId);
    if (!p) return;
    pending.delete(reqId);
    p.resolve(data);
  };

  window.__taktBleReject = function (reqId, name, message, code) {
    const p = pending.get(reqId);
    if (!p) return;
    pending.delete(reqId);
    p.reject(makeBleError(name, message, code));
  };

  window.__taktBleNotify = function (deviceId, serviceUuid, charUuid, base64Value) {
    const dev = deviceRegistry.get(deviceId);
    if (!dev) return;
    const key = normalizeUuid(serviceUuid) + '|' + normalizeUuid(charUuid);
    const ch = dev._charMap.get(key);
    if (!ch) return;
    ch.value = fromBase64(base64Value);
    ch.dispatchEvent({ type: 'characteristicvaluechanged', target: ch, currentTarget: ch });
  };

  window.__taktBleDisconnect = function (deviceId) {
    const dev = deviceRegistry.get(deviceId);
    if (!dev) return;
    dev.gatt.connected = false;
    dev.dispatchEvent({ type: 'gattserverdisconnected', target: dev, currentTarget: dev });
  };

  class TaktBluetoothCharacteristic extends MiniEventTarget {
    constructor(service, info) {
      super();
      this.service = service;
      this.uuid = normalizeUuid(info.uuid);
      this.properties = Object.assign({
        broadcast: false,
        read: false,
        writeWithoutResponse: false,
        write: false,
        notify: false,
        indicate: false,
        authenticatedSignedWrites: false,
        reliableWrite: false,
        writableAuxiliaries: false,
      }, info.properties || {});
      this.value = null;
    }
    async startNotifications() {
      await postNative('startNotifications', {
        deviceId: this.service.device.id,
        serviceUuid: this.service.uuid,
        charUuid: this.uuid,
      });
      return this;
    }
    async stopNotifications() {
      await postNative('stopNotifications', {
        deviceId: this.service.device.id,
        serviceUuid: this.service.uuid,
        charUuid: this.uuid,
      });
      return this;
    }
    async writeValueWithResponse(value) {
      await postNative('writeValue', {
        deviceId: this.service.device.id,
        serviceUuid: this.service.uuid,
        charUuid: this.uuid,
        data: toBase64(value),
        withResponse: true,
      });
    }
    async writeValueWithoutResponse(value) {
      await postNative('writeValue', {
        deviceId: this.service.device.id,
        serviceUuid: this.service.uuid,
        charUuid: this.uuid,
        data: toBase64(value),
        withResponse: false,
      });
    }
    async writeValue(value) {
      const withResp = this.properties.write || !this.properties.writeWithoutResponse;
      if (withResp) return this.writeValueWithResponse(value);
      return this.writeValueWithoutResponse(value);
    }
    async readValue() {
      const res = await postNative('readValue', {
        deviceId: this.service.device.id,
        serviceUuid: this.service.uuid,
        charUuid: this.uuid,
      });
      this.value = fromBase64(res && res.data || '');
      return this.value;
    }
  }

  class TaktBluetoothService {
    constructor(device, uuid) {
      this.device = device;
      this.uuid = normalizeUuid(uuid);
      this.isPrimary = true;
    }
    _wrapChar(info) {
      const norm = normalizeUuid(info.uuid);
      const key = this.uuid + '|' + norm;
      let ch = this.device._charMap.get(key);
      if (!ch) {
        ch = new TaktBluetoothCharacteristic(this, { uuid: norm, properties: info.properties });
        this.device._charMap.set(key, ch);
      } else if (info.properties) {
        Object.assign(ch.properties, info.properties);
      }
      return ch;
    }
    async getCharacteristic(uuid) {
      const target = normalizeUuid(uuid);
      const info = await postNative('getCharacteristic', {
        deviceId: this.device.id,
        serviceUuid: this.uuid,
        charUuid: target,
      });
      return this._wrapChar(info);
    }
    async getCharacteristics() {
      const list = await postNative('getCharacteristics', {
        deviceId: this.device.id,
        serviceUuid: this.uuid,
      });
      return (Array.isArray(list) ? list : []).map(info => this._wrapChar(info));
    }
  }

  class TaktBluetoothGATTServer {
    constructor(device) {
      this.device = device;
      this.connected = false;
    }
    async connect() {
      await postNative('connect', { deviceId: this.device.id });
      this.connected = true;
      return this;
    }
    disconnect() {
      this.connected = false;
      postNative('disconnect', { deviceId: this.device.id }).catch(() => {});
    }
    _wrapService(uuid) {
      const norm = normalizeUuid(uuid);
      let sv = this.device._serviceMap.get(norm);
      if (!sv) {
        sv = new TaktBluetoothService(this.device, norm);
        this.device._serviceMap.set(norm, sv);
      }
      return sv;
    }
    async getPrimaryService(uuid) {
      const target = normalizeUuid(uuid);
      const res = await postNative('getPrimaryService', {
        deviceId: this.device.id,
        serviceUuid: target,
      });
      return this._wrapService(res && res.uuid || target);
    }
    async getPrimaryServices() {
      const list = await postNative('getPrimaryServices', {
        deviceId: this.device.id,
      });
      return (Array.isArray(list) ? list : []).map(item => this._wrapService(typeof item === 'string' ? item : item.uuid));
    }
  }

  class TaktBluetoothDevice extends MiniEventTarget {
    constructor(info) {
      super();
      this.id = String(info.id);
      this.name = info.name || '未命名藍牙裝置';
      this._serviceMap = new Map();
      this._charMap = new Map();
      this.gatt = new TaktBluetoothGATTServer(this);
    }
  }

  function getOrCreateDevice(info) {
    const id = String(info.id);
    let dev = deviceRegistry.get(id);
    if (!dev) {
      dev = new TaktBluetoothDevice(info);
      deviceRegistry.set(id, dev);
    } else if (info.name) {
      dev.name = info.name;
    }
    return dev;
  }

  const bluetoothApi = {
    async getAvailability() {
      try {
        const res = await postNative('getAvailability', {});
        return !!(res && res.available);
      } catch (_) {
        return false;
      }
    },
    async getDevices() {
      try {
        const list = await postNative('getDevices', {});
        return (Array.isArray(list) ? list : []).map(getOrCreateDevice);
      } catch (_) {
        return [];
      }
    },
    async requestDevice(options) {
      const opts = options || {};
      const optionalServices = Array.isArray(opts.optionalServices)
        ? opts.optionalServices.map(normalizeUuid)
        : [];
      const filters = Array.isArray(opts.filters) ? opts.filters : [];
      const info = await postNative('requestDevice', {
        acceptAllDevices: !!opts.acceptAllDevices,
        optionalServices,
        filters,
      });
      return getOrCreateDevice(info);
    },
  };

  try {
    Object.defineProperty(navigator, 'bluetooth', {
      value: bluetoothApi,
      configurable: true,
      enumerable: true,
      writable: false,
    });
  } catch (_) {
    try { navigator.bluetooth = bluetoothApi; } catch (__) {}
  }
})();
