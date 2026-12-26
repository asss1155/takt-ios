import UIKit
import CoreBluetooth

struct DiscoveredDevice {
    let peripheral: CBPeripheral
    let name: String
    var rssi: Int
    let isObdLikely: Bool
}

final class DevicePickerViewController: UIViewController, UITableViewDataSource, UITableViewDelegate, UIAdaptivePresentationControllerDelegate {
    var onSelect: ((CBPeripheral) -> Void)?
    var onCancel: (() -> Void)?
    var onRescan: (() -> Void)?

    private var devices: [DiscoveredDevice] = []
    private var didFinish = false

    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let hintLabel = UILabel()
    private let statusLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)

    private let bgDark = UIColor(red: 11/255, green: 13/255, blue: 16/255, alpha: 1)
    private let cardDark = UIColor(red: 22/255, green: 26/255, blue: 33/255, alpha: 1)
    private let goldAccent = UIColor(red: 218/255, green: 175/255, blue: 70/255, alpha: 1)

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = bgDark
        title = "選擇藍牙 OBD 接頭"

        let appearance = UINavigationBarAppearance()
        appearance.configureWithOpaqueBackground()
        appearance.backgroundColor = bgDark
        appearance.titleTextAttributes = [.foregroundColor: UIColor.white]
        navigationController?.navigationBar.standardAppearance = appearance
        navigationController?.navigationBar.scrollEdgeAppearance = appearance
        navigationController?.navigationBar.tintColor = goldAccent
        navigationController?.presentationController?.delegate = self

        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: "取消",
            style: .plain,
            target: self,
            action: #selector(handleCancel)
        )
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "重新掃描",
            style: .done,
            target: self,
            action: #selector(handleRescan)
        )

        setupLayout()
    }

    private func setupLayout() {
        let headerBox = UIView()
        headerBox.backgroundColor = cardDark
        headerBox.layer.cornerRadius = 12
        headerBox.translatesAutoresizingMaskIntoConstraints = false

        hintLabel.text = "請確認車鑰匙已轉至 ON、接頭亮燈，且不要在 iPhone「設定 → 藍牙」裡先配對。"
        hintLabel.textColor = UIColor(white: 0.78, alpha: 1)
        hintLabel.font = .systemFont(ofSize: 13)
        hintLabel.numberOfLines = 0
        hintLabel.translatesAutoresizingMaskIntoConstraints = false

        spinner.color = goldAccent
        spinner.startAnimating()
        spinner.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.text = "正在搜尋附近的藍牙接頭…"
        statusLabel.textColor = goldAccent
        statusLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        headerBox.addSubview(spinner)
        headerBox.addSubview(statusLabel)
        headerBox.addSubview(hintLabel)

        tableView.backgroundColor = bgDark
        tableView.separatorColor = UIColor(white: 0.2, alpha: 1)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(headerBox)
        view.addSubview(tableView)

        NSLayoutConstraint.activate([
            headerBox.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            headerBox.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            headerBox.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),

            spinner.topAnchor.constraint(equalTo: headerBox.topAnchor, constant: 12),
            spinner.leadingAnchor.constraint(equalTo: headerBox.leadingAnchor, constant: 12),

            statusLabel.centerYAnchor.constraint(equalTo: spinner.centerYAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: spinner.trailingAnchor, constant: 8),
            statusLabel.trailingAnchor.constraint(equalTo: headerBox.trailingAnchor, constant: -12),

            hintLabel.topAnchor.constraint(equalTo: spinner.bottomAnchor, constant: 8),
            hintLabel.leadingAnchor.constraint(equalTo: headerBox.leadingAnchor, constant: 12),
            hintLabel.trailingAnchor.constraint(equalTo: headerBox.trailingAnchor, constant: -12),
            hintLabel.bottomAnchor.constraint(equalTo: headerBox.bottomAnchor, constant: -12),

            tableView.topAnchor.constraint(equalTo: headerBox.bottomAnchor, constant: 8),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    func updateDevices(_ list: [DiscoveredDevice]) {
        devices = list
        if list.isEmpty {
            statusLabel.text = "正在搜尋附近的藍牙接頭…"
        } else {
            statusLabel.text = "已找到 \(list.count) 個藍牙裝置（點一下即可連線）"
        }
        tableView.reloadData()
    }

    func clearDevices() {
        devices = []
        statusLabel.text = "正在重新搜尋附近的藍牙接頭…"
        spinner.startAnimating()
        tableView.reloadData()
    }

    @objc private func handleCancel() {
        guard !didFinish else { return }
        didFinish = true
        dismiss(animated: true) { [weak self] in
            self?.onCancel?()
        }
    }

    @objc private func handleRescan() {
        clearDevices()
        onRescan?()
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        guard !didFinish else { return }
        didFinish = true
        onCancel?()
    }

    // MARK: - UITableViewDataSource

    func numberOfSections(in tableView: UITableView) -> Int {
        return 1
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return max(devices.count, 1)
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cellId = "DeviceCell"
        let cell = tableView.dequeueReusableCell(withIdentifier: cellId)
            ?? UITableViewCell(style: .subtitle, reuseIdentifier: cellId)
        cell.backgroundColor = cardDark
        cell.selectionStyle = devices.isEmpty ? .none : .default

        if devices.isEmpty {
            cell.textLabel?.text = "尚未偵測到藍牙接頭"
            cell.textLabel?.textColor = UIColor(white: 0.65, alpha: 1)
            cell.textLabel?.font = .systemFont(ofSize: 15)
            cell.detailTextLabel?.text = "請將手機靠近 OBD 接頭，或點右上角「重新掃描」"
            cell.detailTextLabel?.textColor = UIColor(white: 0.45, alpha: 1)
            cell.accessoryType = .none
            return cell
        }

        let item = devices[indexPath.row]
        cell.textLabel?.text = item.isObdLikely ? "★ \(item.name)" : item.name
        cell.textLabel?.textColor = item.isObdLikely ? goldAccent : .white
        cell.textLabel?.font = .systemFont(ofSize: 16, weight: item.isObdLikely ? .semibold : .regular)

        let signalText: String
        if item.rssi >= -55 {
            signalText = "訊號極強（\(item.rssi) dBm）"
        } else if item.rssi >= -72 {
            signalText = "訊號良好（\(item.rssi) dBm）"
        } else if item.rssi >= -85 {
            signalText = "訊號普通（\(item.rssi) dBm）"
        } else {
            signalText = "訊號較弱（\(item.rssi) dBm）"
        }
        cell.detailTextLabel?.text = item.isObdLikely ? "推薦 OBD 接頭 · \(signalText)" : signalText
        cell.detailTextLabel?.textColor = UIColor(white: 0.65, alpha: 1)
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    // MARK: - UITableViewDelegate

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard !devices.isEmpty, indexPath.row < devices.count, !didFinish else { return }
        didFinish = true
        let selected = devices[indexPath.row].peripheral
        dismiss(animated: true) { [weak self] in
            self?.onSelect?(selected)
        }
    }
}
