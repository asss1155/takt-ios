import asyncio
import functools
import http.server
import json
import os
import plistlib
import re
import socketserver
import threading
from pathlib import Path
from playwright.async_api import async_playwright

WEB_ROOT = Path("/workspace/car_coder_web")
BRIDGE_JS = Path("/workspace/takt_ios/TAKT/Resources/takt_ble_bridge.js").read_text(encoding="utf-8")
INFO_PLIST = Path("/workspace/takt_ios/TAKT/Info.plist")
SIDESTORE_JSON = Path("/workspace/takt_ios/sidestore.json")

MOCK_NATIVE_SWIFT_JS = r"""
(() => {
  const SVC_18F0 = '000018f0-0000-1000-8000-00805f9b34fb';
  const CHR_WRITE = '00002af1-0000-1000-8000-00805f9b34fb';
  const CHR_NOTIFY = '00002af0-0000-1000-8000-00805f9b34fb';
  const DEV_ID = '11111111-2222-3333-4444-555555555555';

  window.__mockBleMode = 'ok'; // 'ok' | 'cancel' | 'off'
  window.__mockBleLog = [];

  function b64EncodeStr(s) {
    return btoa(s);
  }
  function b64DecodeStr(b64) {
    return atob(b64);
  }

  function elmReply(cmd) {
    const c = cmd.replace(/\r|\n/g, '').trim().toUpperCase();
    if (c === 'ATI') return 'ELM327 v2.3';
    if (c === 'ATZ') return 'ELM327 v2.3';
    if (c === 'ATRV') return '12.6V';
    if (c === 'ATDPN') return 'A6';
    if (c === 'ATDP') return 'AUTO, ISO 15765-4 (CAN 11/500)';
    if (c.startsWith('AT')) return 'OK';
    if (c === '0100') return '41 00 BE 3E A8 13';
    if (c === '0902') return '014\r0: 49 02 01 57 56 57\r1: 5A 5A 5A 41 55 5A 45\r2: 57 30 36 39 31 35 38';
    return 'NO DATA';
  }

  window.webkit = {
    messageHandlers: {
      taktBle: {
        postMessage(msg) {
          const { reqId, action, payload } = msg;
          window.__mockBleLog.push({ action, payload });
          setTimeout(() => {
            if (action === 'getAvailability') {
              return window.__taktBleResolve(reqId, { available: window.__mockBleMode !== 'off' });
            }
            if (action === 'getDevices') {
              return window.__taktBleResolve(reqId, []);
            }
            if (action === 'requestDevice') {
              if (window.__mockBleMode === 'cancel') {
                return window.__taktBleReject(reqId, 'AbortError', '已取消選擇藍牙接頭', 5);
              }
              if (window.__mockBleMode === 'off') {
                return window.__taktBleReject(reqId, 'SecurityError', 'iPhone 藍牙目前關閉，請先開啟藍牙再試一次。', 4);
              }
              return window.__taktBleResolve(reqId, { id: DEV_ID, name: 'vLinker MC-IOS' });
            }
            if (action === 'connect') {
              return window.__taktBleResolve(reqId, { connected: true });
            }
            if (action === 'disconnect') {
              return window.__taktBleResolve(reqId, { disconnected: true });
            }
            if (action === 'getPrimaryService') {
              if (payload.serviceUuid === SVC_18F0) {
                return window.__taktBleResolve(reqId, { uuid: SVC_18F0 });
              }
              return window.__taktBleReject(reqId, 'NotFoundError', '找不到服務', null);
            }
            if (action === 'getPrimaryServices') {
              return window.__taktBleResolve(reqId, [{ uuid: SVC_18F0 }]);
            }
            if (action === 'getCharacteristic') {
              if (payload.charUuid === CHR_WRITE) {
                return window.__taktBleResolve(reqId, {
                  uuid: CHR_WRITE,
                  properties: { write: true, writeWithoutResponse: true }
                });
              }
              if (payload.charUuid === CHR_NOTIFY) {
                return window.__taktBleResolve(reqId, {
                  uuid: CHR_NOTIFY,
                  properties: { notify: true, indicate: false }
                });
              }
              return window.__taktBleReject(reqId, 'NotFoundError', '找不到特徵值', null);
            }
            if (action === 'getCharacteristics') {
              return window.__taktBleResolve(reqId, [
                { uuid: CHR_WRITE, properties: { write: true, writeWithoutResponse: true } },
                { uuid: CHR_NOTIFY, properties: { notify: true } }
              ]);
            }
            if (action === 'startNotifications' || action === 'stopNotifications') {
              return window.__taktBleResolve(reqId, { notifying: action === 'startNotifications' });
            }
            if (action === 'writeValue') {
              const txt = b64DecodeStr(payload.data || '');
              window.__taktBleResolve(reqId, { ok: true });
              const reply = elmReply(txt) + '\r\r>';
              setTimeout(() => {
                window.__taktBleNotify(DEV_ID, SVC_18F0, CHR_NOTIFY, b64EncodeStr(reply));
              }, 8);
              return;
            }
            return window.__taktBleReject(reqId, 'NotSupportedError', 'Unknown action: ' + action, null);
          }, 5);
        }
      }
    }
  };
})();
"""

def start_server():
    class QuietHandler(http.server.SimpleHTTPRequestHandler):
        def log_message(self, format, *args): pass
    handler = functools.partial(QuietHandler, directory=str(WEB_ROOT))
    httpd = socketserver.TCPServer(("127.0.0.1", 0), handler)
    port = httpd.server_address[1]
    t = threading.Thread(target=httpd.serve_forever, daemon=True)
    t.start()
    return httpd, port

async def main():
    # Static checks on Info.plist & sidestore.json
    plist_data = plistlib.loads(INFO_PLIST.read_bytes())
    assert plist_data["CFBundleIdentifier"] == "$(PRODUCT_BUNDLE_IDENTIFIER)"
    assert plist_data["CFBundleShortVersionString"] == "3.2.7"
    assert "藍牙" in plist_data["NSBluetoothAlwaysUsageDescription"]
    assert "bluetooth-central" in plist_data["UIBackgroundModes"]

    ss_data = json.loads(SIDESTORE_JSON.read_text(encoding="utf-8"))
    assert ss_data["apps"][0]["bundleIdentifier"] == "com.takt.carcoder"
    assert ss_data["apps"][0]["versions"][0]["version"] == "3.2.7"
    print("PASS [Static]: Info.plist XML & sidestore.json schema valid")

    httpd, port = start_server()
    base_url = f"http://127.0.0.1:{port}/index.html"
    console_errors = []
    page_errors = []

    try:
        async with async_playwright() as p:
            browser = await p.chromium.launch(executable_path="/usr/bin/google-chrome", args=["--no-sandbox"])
            # Standard iOS WKWebView UA (NO Bluefy in UA!)
            ios_ua = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148"
            ctx = await browser.new_context(viewport={"width": 390, "height": 844}, user_agent=ios_ua)
            await ctx.add_init_script(MOCK_NATIVE_SWIFT_JS)
            await ctx.add_init_script(BRIDGE_JS)
            page = await ctx.new_page()

            page.on("pageerror", lambda err: page_errors.append(str(err)))
            page.on("console", lambda msg: console_errors.append(msg.text) if msg.type == "error" else None)

            # Test-only in-memory lic.js route intercept (does NOT touch lic.js on disk)
            async def _lic_route(route):
                t = (WEB_ROOT / "js/lic.js").read_text(encoding="utf-8")
                t = re.sub(r"export async function ensureLicensed\(\) \{", "export async function ensureLicensed() { return 'owner';", t)
                await route.fulfill(status=200, content_type="application/javascript", body=t)
            await ctx.route("**/js/lic.js*", _lic_route)
            await ctx.add_init_script("try{localStorage.setItem('cc3.tutSeen','true')}catch(e){}")

            await page.goto(base_url + "#/connect", wait_until="domcontentloaded")
            await page.wait_for_timeout(1200)
            await page.wait_for_selector("#c-ble", timeout=10000)
            await page.wait_for_timeout(400)

            # Test 1: Bridge API & TAKT transport detection
            t1 = await page.evaluate(r"""async () => {
              const mod = await import('./js/transport.js');
              const chk = await mod.bleCheck();
              const uuid = window.BluetoothUUID.getService(0x18f0);
              return {
                nativeFlag: !!window.__TAKT_NATIVE_IOS__,
                supported: mod.BlePort.supported(),
                chk,
                uuid,
                cBleText: document.querySelector('#c-ble')?.innerText || ''
              };
            }""")
            assert t1["nativeFlag"] is True, t1
            assert t1["supported"] is True, t1
            assert t1["chk"] == {"hasApi": True, "available": True}, t1
            assert t1["uuid"] == "000018f0-0000-1000-8000-00805f9b34fb", t1
            assert "不支援" not in t1["cBleText"], t1
            print("PASS [Test 1]: Native WKWebView bridge detected by TAKT (without Bluefy UA)")

            # Test 2: Full BlePort open + ATI probe + ATZ/ATRV transact + disconnect via bridge
            t2 = await page.evaluate(r"""async () => {
              const { BlePort, requestBleDevice } = await import('./js/transport.js');
              const dev = await requestBleDevice();
              const port = new BlePort();
              port.adopt(dev);
              await port.open();
              const atrv = await port.transact('ATRV\r', 2000);
              let dropped = false;
              port.on('disconnect', () => { dropped = true; });
              window.__taktBleDisconnect(dev.id);
              await new Promise(r => setTimeout(r, 30));
              return {
                name: port.name,
                profile: port.profile,
                probeOk: port.probeOk,
                atrv: atrv.trim(),
                dropped
              };
            }""")
            assert t2["name"] == "vLinker MC-IOS", t2
            assert "18F0" in t2["profile"], t2
            assert t2["probeOk"] is True, t2
            assert "12.6V" in t2["atrv"], t2
            assert t2["dropped"] is True, t2
            print("PASS [Test 2]: Full BlePort.open() -> 18F0 -> ATI probe -> ATRV=12.6V -> gattserverdisconnected")

            # Test 3: Real DOM click on #c-ble in #/connect screen
            await page.evaluate("() => { window.__mockBleLog = []; }")
            await page.click("#c-ble")
            await page.wait_for_timeout(1200)
            actions = await page.evaluate("() => window.__mockBleLog.map(x => x.action)")
            assert "requestDevice" in actions, actions
            assert "connect" in actions, actions
            assert "startNotifications" in actions, actions
            assert "writeValue" in actions, actions
            print("PASS [Test 3]: Real UI click on #c-ble drove full CoreBluetooth bridge sequence:", actions[:8])

            # Test 4: User cancel (AbortError)
            t4 = await page.evaluate(r"""async () => {
              const { requestBleDevice, isBleCancel, explainBleError } = await import('./js/transport.js');
              window.__mockBleMode = 'cancel';
              try {
                await requestBleDevice();
                return { ok: false };
              } catch (e) {
                return { ok: true, isCancel: isBleCancel(e), exp: explainBleError(e) };
              } finally {
                window.__mockBleMode = 'ok';
              }
            }""")
            assert t4["ok"] is True and t4["isCancel"] is True and t4["exp"]["title"] == "你取消了選擇", t4
            print("PASS [Test 4]: Cancel returns AbortError -> 「你取消了選擇」")

            # Test 5: Bluetooth off (SecurityError)
            t5 = await page.evaluate(r"""async () => {
              const { requestBleDevice, explainBleError } = await import('./js/transport.js');
              window.__mockBleMode = 'off';
              try {
                await requestBleDevice();
                return { ok: false };
              } catch (e) {
                return { ok: true, name: e.name, exp: explainBleError(e) };
              } finally {
                window.__mockBleMode = 'ok';
              }
            }""")
            assert t5["ok"] is True and t5["name"] == "SecurityError" and "藍牙" in t5["exp"]["title"], t5
            print("PASS [Test 5]: Bluetooth off returns SecurityError ->", t5["exp"]["title"])

            await browser.close()
    finally:
        httpd.shutdown()

    assert len(page_errors) == 0, f"Uncaught page errors: {page_errors}"
    assert len(console_errors) == 0, f"Console errors: {console_errors}"
    print("PASS [Runtime]: ZERO uncaught page errors, ZERO console errors!")

asyncio.run(main())
