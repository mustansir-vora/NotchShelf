import SwiftUI

/// Settings › Shelf › Share links: recent links, the decrypt page and your own R2 bucket.
struct ShareLinkSettings: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject private var links = ShareLinks.shared
    @LocalState private var secret = ""
    @LocalState private var hasSecret = false
    @LocalState private var status: String?
    @LocalState private var checking = false

    var body: some View {
        Group {
            Section {
                if links.links.isEmpty {
                    Text("Right-click a file on the shelf and choose Share Link. Links you make are listed here until they expire.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(links.links) { link in
                        HStack(spacing: 8) {
                            Image(systemName: link.host == .r2 ? "externaldrive.fill.badge.icloud" : "lock.fill")
                                .foregroundStyle(.secondary)
                                .frame(width: 18)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(link.name).lineLimit(1).truncationMode(.middle)
                                Text(link.isExpired ? "Expired" : "\(link.host == .r2 ? "R2" : "Litterbox") · expires \(link.expires.formatted(.relative(presentation: .named)))")
                                    .font(.caption)
                                    .foregroundStyle(link.isExpired ? .red : .secondary)
                            }
                            Spacer()
                            Button("Copy") { links.copy(link) }.disabled(link.isExpired)
                            Button {
                                Task {
                                    do { try await links.remove(link) } catch { status = error.localizedDescription }
                                }
                            } label: { Image(systemName: "trash") }
                            .help(link.host == .r2 ? "Delete the file from your bucket and forget the link" : "Forget the link (Litterbox deletes the file when it expires)")
                        }
                    }
                }
            } header: {
                Text("Share links")
            } footer: {
                Text("Litterbox links are encrypted on this Mac; the key is only in the link, so Litterbox can't open the file, but anyone with the link can. Several files are zipped into one link.")
            }

            Section {
                LabeledContent("Decrypt page") {
                    HStack {
                        TextField("", text: $settings.sharePageURL, prompt: Text(ShareLinks.defaultPage))
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 300)
                        Button("Open") { if let url = URL(string: links.pageURL) { NSWorkspace.shared.open(url) } }
                    }
                }
            } footer: {
                Text("Encrypted links open this page, which downloads and decrypts the file in the browser. It's docs/share/index.html in NotchShelf's repository, served by GitHub Pages; you can host the same file anywhere.")
            }

            Section {
                TextField("Account ID", text: $settings.r2AccountID)
                TextField("Bucket", text: $settings.r2Bucket)
                TextField("Access key ID", text: $settings.r2AccessKey)
                SecureField("Secret access key", text: $secret, prompt: Text(hasSecret ? "Saved in your keychain" : "Paste it here"))
                    .onSubmit(saveSecret)
                HStack {
                    Button("Save Key") { saveSecret() }.disabled(secret.isEmpty || settings.r2AccessKey.isEmpty)
                    Button(checking ? "Checking…" : "Check and Delete Uploads After 3 Days") { check() }
                        .disabled(links.r2 == nil || checking)
                    Spacer()
                    if links.r2 != nil { Label("Ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                }
                if let status { Text(status).font(.caption).foregroundStyle(.secondary) }
            } header: {
                Text("Your Cloudflare R2 bucket (optional)")
            } footer: {
                Text("Uploads go straight to your own bucket, and the link stops working when it expires (7 days at most). In Cloudflare, create an R2 bucket and an API token with Object Read & Write for it. To let NotchShelf add the rule that deletes uploads after 3 days, the token needs Admin Read & Write; or add that rule yourself for the prefix notchshelf/. The secret is kept in your keychain.")
            }
        }
        .onAppear { hasSecret = ShareKeychain.secret(account: settings.r2AccessKey) != nil }
        .onChange(of: settings.r2AccessKey) { _, account in hasSecret = ShareKeychain.secret(account: account) != nil }
    }

    private func saveSecret() {
        let account = settings.r2AccessKey.trimmingCharacters(in: .whitespaces)
        guard !account.isEmpty, !secret.isEmpty else { return }
        if ShareKeychain.setSecret(secret.trimmingCharacters(in: .whitespacesAndNewlines), account: account) {
            secret = ""
            hasSecret = true
            status = "The secret is saved in your keychain."
            links.objectWillChange.send()
        } else {
            status = "The keychain didn't take the secret."
        }
    }

    private func check() {
        guard let bucket = links.r2 else { return }
        checking = true
        Task {
            defer { checking = false }
            do {
                switch try await bucket.addExpiryRule(days: 3, transport: links.transport) {
                case .added: status = "Connected. Uploads in notchshelf/ are now deleted after 3 days."
                case .alreadySet: status = "Connected. The 3-day rule is already in place."
                case .otherRules: status = "Connected. The bucket has lifecycle rules of its own, so NotchShelf left them alone: add one in Cloudflare that deletes notchshelf/ after 3 days."
                }
            } catch {
                status = error.localizedDescription
            }
        }
    }
}
