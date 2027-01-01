import UIKit

final class LogViewController: UIViewController {
    private let textView = UITextView()
    private let engine = AirCardEngine.shared

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Access Log"
        view.backgroundColor = .systemBackground

        textView.isEditable = false
        textView.isSelectable = false
        textView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        textView.textColor = .label
        textView.backgroundColor = .secondarySystemBackground
        textView.layer.cornerRadius = 12
        textView.layer.cornerCurve = .continuous
        textView.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 12, right: 10)
        textView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(textView)
        NSLayoutConstraint.activate([
            textView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            textView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            textView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            textView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
        ])

        navigationItem.rightBarButtonItems = [
            UIBarButtonItem(image: UIImage(systemName: "arrow.clockwise"), style: .plain, target: self, action: #selector(reloadLog)),
        ]
        reloadLog()
    }

    @objc private func reloadLog() {
        let log = engine.accessLog()
        textView.text = log.isEmpty ? "(access log is empty)" : log
        let length = (textView.text as NSString).length
        let range = NSRange(location: max(0, length - 1), length: 0)
        textView.scrollRangeToVisible(range)
    }

}
