import UIKit
import UniformTypeIdentifiers

final class ShareController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let title = UILabel()
        title.text = "VelaIPA · 正在读取网址"
        title.numberOfLines = 0
        title.textAlignment = .center
        let copy = UIButton(configuration: .filled())
        copy.setTitle("复制后到 VelaIPA 粘贴识别", for: .normal)
        copy.isEnabled = false
        let close = UIButton(type: .system)
        close.setTitle("取消", for: .normal)
        close.addAction(UIAction { [weak self] _ in self?.extensionContext?.completeRequest(returningItems: nil) }, for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [title, copy, close])
        stack.axis = .vertical
        stack.spacing = 22
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([stack.centerYAnchor.constraint(equalTo: view.centerYAnchor), stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 22), stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -22)])
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        guard let provider = items.flatMap({ $0.attachments ?? [] }).first(where: { $0.hasItemConformingToTypeIdentifier(UTType.url.identifier) }) else { title.text = "没有网页地址"; return }
        provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { [weak self] item, _ in
            DispatchQueue.main.async {
                guard let url = item as? URL, let host = url.host, ["http","https"].contains(url.scheme ?? ""), url.user == nil, url.password == nil else { title.text = "无法读取网页地址"; return }
                title.text = host
                copy.isEnabled = true
                copy.addAction(UIAction { [weak self] _ in
                    UIPasteboard.general.setItems([[UTType.url.identifier: url as NSURL, UTType.utf8PlainText.identifier: url.absoluteString]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(300)])
                    self?.extensionContext?.completeRequest(returningItems: nil)
                }, for: .touchUpInside)
            }
        }
    }
}