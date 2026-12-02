import AppKit
import ChiefComposition
import ChiefPluginAPI
import ChiefPluginUI
import SwiftUI

@testable import ChiefCore
@testable import ChiefUI

@MainActor final class Workspace {
  let host: NativeWorkspacePresentation
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  init() throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let client = RuntimeClient(profile: try RuntimeProfile(dataDirectory: directory))
    let workspace = NativeWorkspaceModel(
      client: client, preferences: DesktopPreferences(directory: directory),
      plugins: try NativePlugins.make())
    let record = try HarnessThread(
      id: "moku", harnessID: "codex", revision: 1, sessionState: .null,
      observation: .init(latestExecution: nil), cwd: "/fixture", settings: .object([:]),
      createdAt: 1, updatedAt: 2,
      title: "Chief", tags: [], moku: true, transcript: .array([])
    ).json
    try workspace.catalog.install(
      .object([
        "revision": .integer(1), "settingsRevision": .integer(0),
        "defaultCwd": .text("/fixture"), "settings": .object([:]), "threads": .array([record]),
        "executions": .array([]), "applicationThreads": .array([]),
      ]))
    let messages = ["看看最近做过的事。", "刚整理好今天的更新。", "把输入框和图标的动效也放在一起比较吧。", "可以，在上方切换场景，随时可以反向播放。"]
      .enumerated().map { i, text -> JSONValue in
        .object([
          "id": .text(String(i)), "role": .text(i % 2 == 0 ? "user" : "chief"),
          "createdAt": .integer(1_786_000_000_000 + Int64(i)), "text": .text(text),
        ])
      }
    try RuntimeOfflineStore(storageDirectory: client.storageDirectory, hostID: nil).saveContent(
      .object(["messages": .array(messages)]), thread: "moku", scope: .mokuConversation(before: nil)
    )
    host = NativeWorkspacePresentation(workspace: workspace)
    host.scene.setWindowVisible(true)
  }
  func change(_ mode: Int, _ open: Bool) {
    if mode == 0 {
      if open {
        host.scene.openConversation(source: .init(host.workspace))
      } else {
        host.scene.closeConversation()
      }
    } else {
      host.scene.setInputOpen(open)
    }
  }
}
struct Lane: View {
  let workspace: Workspace
  let before: Bool
  var mode: Int
  var turned: Bool
  var eyes: some View {
    ChiefUI.NativeMokuBlinkingEyes(expression: .idle, focus: 0).frame(width: 58, height: 49)
  }
  @ViewBuilder var logo: some View {
    if let harness = workspace.host.workspace.plugins.harnesses.modules.first(where: {
      $0.descriptor.id == "codex"
    }) {
      harness.logo(size: 24)
    }
  }
  var body: some View {
    let h = workspace.host
    ZStack {
      Color(white: 0.145)
      if mode == 2 {
        RoundedRectangle(cornerRadius: 24).fill(.black.opacity(0.75)).frame(width: 168, height: 44)
        if before {
          BaselineFlip(progress: turned ? 1 : 0, front: eyes, back: logo)
            .animation(NativeReadingPageTiming.openingAnimation, value: turned)
            .frame(width: 58, height: 49)
        } else {
          NativeMokuIdentityFlip(
            showingBack: turned, animated: true, onSettled: {}, front: eyes, back: logo
          )
          .frame(width: 58, height: 49)
        }
      } else {
        NativeMokuScene(state: h.scene) {
          Color(white: 0.145)
        } dock: {
          if before {
            BaselineDock(
              state: h.scene, draft: h.dockDraft, cwd: "/fixture", presentation: h.moku,
              overviewAllowsIdleReading: { true }, onSend: { _ in }, onCancel: {})
          } else {
            NativeMokuDock(
              state: h.scene, draft: h.dockDraft, cwd: "/fixture", presentation: h.moku,
              overviewAllowsIdleReading: { true }, onSend: { _ in }, onCancel: {})
          }
        } settings: {
          EmptyView()
        }
      }
    }
    .coordinateSpace(name: "workspace").environment(\.scenePhase, .active).environment(
      \.colorScheme, .dark)
  }
}
