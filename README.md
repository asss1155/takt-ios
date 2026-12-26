# TAKT iOS 原生藍牙外殼（SideStore 自動續簽版）

本專案將 TAKT 車用診斷座艙（`https://car-coder-v3.asd123556656.workers.dev/`）封裝為原生 iPhone App（`TAKT.ipa`）：
- 內建 iOS CoreBluetooth 藍牙橋接，直接支援 `vLinker MC-IOS`、`OBDLink`、`BFN AD60` 等 BLE OBD 接頭，**不再需要 Bluefy 瀏覽器**。
- 採用「薄外殼＋線上即時載入」架構：99% 功能與車型指令更新自動生效，不需重裝或重簽。
- 透過 GitHub Actions（`macos-latest`）自動編譯未簽名 arm64 `TAKT.ipa` 並發布 GitHub Release 與 SideStore 更新來源（`sidestore.json`）。
