import SwiftUI

struct FeedsPane: View {
    @ObservedObject var s = FeedSettings.shared
    @ObservedObject var feeds = Feeds.shared
    @State private var repos = FeedSettings.shared.githubReposText

    var body: some View {
        Form {
            Section("GitHub Actions") {
                Toggle("Show workflow runs", isOn: $s.githubEnabled)
                TextField("Repositories", text: $repos, prompt: Text("owner/repo, owner/repo"))
                    .onSubmit { s.githubReposText = repos; repos = s.githubReposText }
                Stepper("Check every \(Int(s.githubInterval)) seconds, \(Int(s.githubFastInterval)) while a run is going",
                        value: $s.githubInterval, in: 15...600, step: 15)
                footer(.github, "Uses the gh command-line tool and its signed-in account. Press Return to save the repository list.")
            }

            Section("Vercel") {
                Toggle("Show deployments", isOn: $s.vercelEnabled)
                Stepper("Check every \(Int(s.vercelInterval)) seconds, \(Int(s.vercelFastInterval)) while deploying",
                        value: $s.vercelInterval, in: 20...600, step: 10)
                footer(.vercel, "Uses the vercel command-line tool and lists recent deployments across every project in its current team.")
            }

            Section("iOS Simulator") {
                Toggle("Show when a simulator boots or shuts down", isOn: $s.simulatorEnabled)
                footer(.simulator, "Checks xcrun simctl every \(Int(s.simulatorInterval)) seconds.")
            }

        }
        .formStyle(.grouped)
        .onDisappear { s.githubReposText = repos }
    }

    private func footer(_ kind: FeedKind, _ help: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                if let line = feeds.status[kind] { Text(line).font(.caption) }
                Text(help).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Check now") {
                if kind == .github { s.githubReposText = repos; repos = s.githubReposText }
                Feeds.shared.checkNow(kind)
            }
        }
    }

}
