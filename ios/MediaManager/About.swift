import SwiftUI

/// Settings → About Prism: the version, the privacy policy and support, and the credits for the sites whose details
/// and pictures Prism shows (TMDB's with its logo and notice, as its terms ask).
struct AboutPage: View {
    var body: some View {
        List {
            Section {
                VStack(spacing: 10) {
                    AppMark(size: 64)
                    Text("Prism").font(.title2.bold())
                    Text(About.version).font(.subheadline).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .listRowBackground(Color.clear)
            }
            Section {
                link("Privacy Policy", "hand.raised.fill", .blue, About.privacyPolicy)
                link("Support", "questionmark", .green, About.support)
                link("Source Code", "chevron.left.forwardslash.chevron.right", .gray, About.sourceCode)
            } footer: {
                Text(About.promise)
            }
            Section("Details and Pictures") {
                ForEach(About.credits) { credit in
                    Link(destination: credit.site) { CreditRow(credit: credit) }
                        .foregroundStyle(.primary)
                }
            }
        }
        .navigationTitle("About Prism")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func link(_ title: String, _ symbol: String, _ color: Color, _ url: URL) -> some View {
        Link(destination: url) {
            LabeledContent {
                Image(systemName: "arrow.up.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            } label: {
                Label { Text(title).foregroundStyle(.primary) } icon: { SettingsIcon(symbol: symbol, color: color) }
            }
        }
    }
}

private struct CreditRow: View {
    let credit: About.Credit

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                if credit.notice != nil, let logo = About.tmdbLogo {
                    logo.resizable().scaledToFit().frame(height: 13).accessibilityLabel(credit.name)
                } else {
                    Text(credit.name).font(.body.weight(.medium))
                }
                Spacer()
                Image(systemName: "arrow.up.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            Text(credit.what).font(.subheadline).foregroundStyle(.secondary)
            if let notice = credit.notice {
                Text(notice).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}
