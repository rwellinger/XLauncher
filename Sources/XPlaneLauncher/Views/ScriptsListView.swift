//
//  Copyright (c) 2026 Jeremie Corbier
//
//  Permission is hereby granted, free of charge, to any person obtaining a copy
//  of this software and associated documentation files (the "Software"), to deal
//  in the Software without restriction, including without limitation the rights
//  to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
//  copies of the Software, and to permit persons to whom the Software is
//  furnished to do so, subject to the following conditions:
//
//  The above copyright notice and this permission notice shall be included in all
//  copies or substantial portions of the Software.
//
//  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
//  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
//  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
//  AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
//  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
//  OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
//  SOFTWARE.
//

import SwiftUI

struct ScriptsListView: View {
    @Environment(PluginManager.self) var pluginManager
    @State private var showingFileImporter = false

    var body: some View {
        VStack(spacing: 0) {
            List {
                ForEach(pluginManager.launchScripts) { script in
                    ScriptRow(script: script)
                }
                .onDelete(perform: deleteItems)

                if pluginManager.launchScripts.isEmpty {
                    ContentUnavailableView {
                        Label("No Scripts", systemImage: "terminal")
                    } description: {
                        Text("Add shell scripts to run before X-Plane starts.")
                    }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)

            HStack {
                Button(action: { showingFileImporter = true }) {
                    Label("Add Script", systemImage: "plus")
                }
                Spacer()
                Text("Environment variables: Settings > Script Environment")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 8)
        }
        .padding()
        .fileImporter(
            isPresented: $showingFileImporter,
            allowedContentTypes: [.shellScript, .plainText],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                for url in urls {
                    pluginManager.addScript(name: url.lastPathComponent, path: url.path)
                }
            case .failure(let error):
                pluginManager.lastErrorMessage = "Failed to import script: \(error.localizedDescription)"
            }
        }
    }

    func deleteItems(at offsets: IndexSet) {
        // Resolve first: deleting shifts the remaining indices.
        for script in offsets.map({ pluginManager.launchScripts[$0] }) {
            pluginManager.deleteScript(script)
        }
    }
}

struct ScriptRow: View {
    @Environment(PluginManager.self) var pluginManager
    let script: PluginManager.LaunchScript

    var body: some View {
        HStack {
            Image(systemName: "terminal.fill")
                .foregroundStyle(script.isEnabled ? .green : .secondary)

            VStack(alignment: .leading) {
                Text(URL(fileURLWithPath: script.path).lastPathComponent)
                    .font(.body)
                Text(script.path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .truncationMode(.middle)
                    .lineLimit(1)
            }

            Spacer()

            Toggle("", isOn: Binding(
                get: { script.isEnabled },
                set: { _ in pluginManager.toggleScript(script) }
            ))
            .toggleStyle(.switch)
        }
        .padding(.vertical, 4)
        .contextMenu {
            Button("Delete", role: .destructive) {
                pluginManager.deleteScript(script)
            }
        }
    }
}
