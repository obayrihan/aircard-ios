import UIKit
import UniformTypeIdentifiers

final class SettingsViewController: UITableViewController, UIDocumentPickerDelegate {
    private let engine = AirCardEngine.shared
    private var status: AccessStatus?
    private var backupSummary: BackupSummary?
    private var tableRefreshControl: UIRefreshControl?

    init() {
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private enum Row {
        case accessMode
        case worseQuery
        case hotdogCarrier
        case hotdogStatus
        case accessRoute
        case relayFolder
        case resetAccess
        case backupInfo
        case accessLog
        case copyDiagnostics
        case version
        case credits
    }

    private let sections: [[Row]] = [
        [.accessMode, .worseQuery, .hotdogCarrier, .hotdogStatus, .accessRoute, .relayFolder, .resetAccess],
        [.backupInfo, .accessLog, .copyDiagnostics],
        [.version, .credits],
    ]

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Settings"
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "Cell")
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 64
        let control = UIRefreshControl()
        control.addTarget(self, action: #selector(refresh), for: .valueChanged)
        tableView.refreshControl = control
        tableRefreshControl = control
        refresh()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refresh()
    }

    @objc private func refresh() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let status = self.engine.accessStatus()
            let backup = self.engine.backupSummary()
            DispatchQueue.main.async {
                self.status = status
                self.backupSummary = backup
                self.tableRefreshControl?.endRefreshing()
                self.tableView.reloadData()
            }
        }
    }

    // MARK: - Table

    override func numberOfSections(in tableView: UITableView) -> Int {
        sections.count
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        sections[section].count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch section {
        case 0: return "File Access"
        case 1: return "Diagnostics"
        default: return "About"
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if section == 0 {
            return "AirCard needs access to /private/var/mobile/Library/Passes/Cards to read Wallet card faces and write skins. On iOS 26+, worse_query uses an App Group. On iOS 15–18 and iOS 27.3 beta 2+, hotd0g is used; if no FileProvider carrier is found automatically, choose any folder under On My iPhone."
        }
        if section == 1 {
            return "Card backups are stored in AirCard's Documents folder and are visible in the system Files app. Restore Original in a card's detail page uses these backups. The detailed access log stays in the app. Copy Diagnostics omits the raw log and filesystem identifiers."
        }
        return nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let row = sections[indexPath.section][indexPath.row]
        let cell = tableView.dequeueReusableCell(withIdentifier: "Cell", for: indexPath)
        cell.accessoryType = .none
        var content = cell.defaultContentConfiguration()
        content.textProperties.numberOfLines = 0
        content.textProperties.color = .label
        content.secondaryTextProperties.numberOfLines = 0
        content.secondaryTextProperties.color = .secondaryLabel

        switch row {
        case .accessMode:
            content.text = "Access Mode"
            content.secondaryText = status?.summary ?? "Checking…"
        case .worseQuery:
            content.text = "worse_query"
            content.secondaryText = worseQueryDescription
        case .hotdogCarrier:
            content.text = "hotd0g Carrier"
            content.secondaryText = status?.carrierDescription ?? "Checking…"
        case .hotdogStatus:
            content.text = "hotd0g Status"
            content.secondaryText = status?.hotdogStatus ?? "Checking…"
        case .accessRoute:
            content.text = "Access Route"
            content.secondaryText = status?.routeDescription ?? "Automatic"
            cell.accessoryType = .disclosureIndicator
        case .relayFolder:
            content.text = "Choose Relay Folder…"
            content.secondaryText = "Pick any folder under On My iPhone if hotd0g needs a FileProvider carrier."
            cell.accessoryType = .disclosureIndicator
        case .resetAccess:
            content.text = "Reset Access State"
            content.textProperties.color = .systemOrange
            content.secondaryText = "Clears hotd0g connection and access cache state."
        case .backupInfo:
            content.text = "Card Backups"
            if let summary = backupSummary {
                if summary.unitCount > 0 {
                    content.secondaryText = "\(summary.unitCount) backup set(s), \(summary.fileCount) file(s)\n\(summary.pathDescription)"
                } else {
                    content.secondaryText = "No backups yet\n\(summary.pathDescription)"
                }
            } else {
                content.secondaryText = "Checking…"
            }
        case .accessLog:
            content.text = "Access Log"
            cell.accessoryType = .disclosureIndicator
        case .copyDiagnostics:
            content.text = "Copy Diagnostics"
        case .version:
            content.text = "Version"
            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
            let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
            content.secondaryText = "\(version) (\(build))"
        case .credits:
            content.text = "Credits & Licenses"
            cell.accessoryType = .disclosureIndicator
        }
        cell.contentConfiguration = content
        return cell
    }

    private var worseQueryDescription: String {
        guard let status = status else { return "Checking…" }
        if status.directAccess { return "Not needed (direct no-sandbox access)" }
        if status.worseQueryAvailable { return "Available" }
        if !status.worseQuerySupportedOS {
            return "Unavailable on this iOS build (patched or below iOS 26) — hotd0g is used instead."
        }
        if status.appGroup == nil {
            return "Unavailable — no App Group entitlement (use hotd0g only build)."
        }
        return "Unavailable"
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let row = sections[indexPath.section][indexPath.row]
        switch row {
        case .accessRoute:
            presentRoutePicker()
        case .relayFolder:
            presentFolderPicker()
        case .resetAccess:
            presentConfirm(
                title: "Reset access state?",
                message: "This forgets the hotd0g connection and resets the access token cache. Nothing is deleted.",
                confirmTitle: "Reset",
                destructive: true
            ) { [weak self] in
                guard let self else { return }
                DispatchQueue.global(qos: .userInitiated).async {
                    self.engine.resetAccessState()
                    DispatchQueue.main.async {
                        self.refresh()
                        self.presentAlert(title: "Access State Reset")
                    }
                }
            }
        case .accessLog:
            navigationController?.pushViewController(LogViewController(), animated: true)
        case .copyDiagnostics:
            copyDiagnostics()
        case .credits:
            navigationController?.pushViewController(AboutViewController(), animated: true)
        default:
            break
        }
    }

    private func presentRoutePicker() {
        let current = status?.route ?? 0
        let alert = UIAlertController(title: "Access Route", message: "worse_query is used first in Automatic mode, with hotd0g as fallback.", preferredStyle: .actionSheet)
        let options: [(String, Int)] = [
            ("Automatic", 0),
            ("Prefer hotd0g", 1),
            ("worse_query only", 2),
        ]
        for (title, value) in options {
            let label = value == current ? "\(title) ✓" : title
            alert.addAction(UIAlertAction(title: label, style: .default) { [weak self] _ in
                guard let self else { return }
                self.engine.setAccessRoute(value)
                self.refresh()
            })
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        if let popover = alert.popoverPresentationController {
            popover.sourceView = view
            popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
            popover.permittedArrowDirections = []
        }
        presentSafely(alert)
    }

    private func presentFolderPicker() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        presentSafely(picker)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let accepted = self.engine.setCarrierFolder(url)
            DispatchQueue.main.async {
                if accepted {
                    Haptics.success()
                    self.refresh()
                    self.presentAlert(title: "Relay Folder Saved", message: "hotd0g can now use the selected folder as a FileProvider carrier.")
                } else {
                    Haptics.warning()
                    self.presentAlert(
                        title: "Invalid Folder",
                        message: "Choose a regular folder under On My iPhone (iCloud Drive folders usually do not work as a relay)."
                    )
                }
            }
        }
    }

    private func copyDiagnostics() {
        var lines: [String] = []
        lines.append("AirCard iOS Diagnostics")
        lines.append("Date: \(ISO8601DateFormatter().string(from: Date()))")
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        lines.append("App: \(version) (\(build))")
        lines.append("iOS: \(UIDevice.current.systemVersion)")
        if let status = status {
            lines.append("Access Mode: \(status.summary)")
            lines.append("worse_query available: \(status.worseQueryAvailable)")
            lines.append("worse_query supported OS: \(status.worseQuerySupportedOS)")
            lines.append("App Group configured: \(status.appGroup != nil)")
            lines.append("hotd0g carrier: \(status.carrierDescription)")
            lines.append("Access Route: \(status.routeDescription)")
        }
        if let summary = backupSummary {
            lines.append("Card backups: \(summary.unitCount) set(s), \(summary.fileCount) file(s)")
        }
        UIPasteboard.general.setItems(
            [[UTType.plainText.identifier: lines.joined(separator: "\n")]],
            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(300)]
        )
        Haptics.success()
        presentAlert(title: "Diagnostics Copied", message: "A limited diagnostic summary was copied locally. It expires in five minutes; the detailed access log was not copied.")
    }
}
