import SwiftUI
import WallspaceCore

@MainActor
private enum LiveAppRuntime {
    static let sharedViewModel: AppViewModel = AppViewModel.makeLive()
}

@main
struct WallspaceAppMain: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow

    private var viewModel: AppViewModel {
        LiveAppRuntime.sharedViewModel
    }

    var body: some Scene {
        WindowGroup(WallspaceCoreInfo.appName, id: "main") {
            RootShellView(
                viewModel: viewModel,
                onImportRequested: {
                    Task {
                        await ImportPanelCoordinator.presentImportFilesPanel(using: viewModel)
                    }
                },
                onOpenSettings: {
                    appDelegate.revealOrOpenSettingsWindow()
                }
            )
            .frame(minWidth: 900, minHeight: 620)
            .preferredColorScheme(.dark)
            .onAppear {
                appDelegate.openMainWindowHandler = {
                    openWindow(id: "main")
                }
                appDelegate.openSettingsWindowHandler = {
                    openWindow(id: "settings")
                }
                appDelegate.attach(viewModel: viewModel)
            }
        }
        .handlesExternalEvents(matching: Set(["main"]))
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1240, height: 820)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings...") {
                    appDelegate.revealOrOpenSettingsWindow()
                }
                .keyboardShortcut(",", modifiers: [.command])
            }

            CommandGroup(replacing: .newItem) {
                ImportCommandButton(viewModel: viewModel)
            }

            CommandMenu("Navigate") {
                Button("Search Wallpapers...") {
                    if viewModel.isSearchOverlayPresented {
                        viewModel.closeSearchOverlay()
                    } else {
                        viewModel.openSearchOverlay()
                    }
                }
                .keyboardShortcut("k", modifiers: [.command])

                Divider()

                Button("Home") {
                    selectTab(.home)
                }
                .keyboardShortcut("1", modifiers: [.command])

                Button("Explore") {
                    selectTab(.explore)
                }
                .keyboardShortcut("2", modifiers: [.command])

                Button("Popular") {
                    selectTab(.popular)
                }
                .keyboardShortcut("3", modifiers: [.command])

                Button("Playlists") {
                    selectTab(.playlists)
                }
                .keyboardShortcut("4", modifiers: [.command])

                Button("Custom") {
                    selectTab(.custom)
                }
                .keyboardShortcut("5", modifiers: [.command])
            }
        }

        Window("Settings", id: "settings") {
            SettingsView(viewModel: viewModel)
                .frame(minWidth: 680, minHeight: 500)
                .preferredColorScheme(.dark)
                .onAppear {
                    appDelegate.openMainWindowHandler = {
                        openWindow(id: "main")
                    }
                    appDelegate.openSettingsWindowHandler = {
                        openWindow(id: "settings")
                    }
                    appDelegate.attach(viewModel: viewModel)
                }
        }
        .defaultSize(width: 760, height: 580)
    }

    @MainActor
    private func selectTab(_ tab: WallspaceTab) {
        viewModel.closeSearchOverlay()
        viewModel.closeFullscreen()
        viewModel.selectedTab = tab
    }
}

private struct ImportCommandButton: View {
    let viewModel: AppViewModel

    var body: some View {
        Button("Import Wallpapers...") {
            viewModel.closeSearchOverlay()
            Task {
                await ImportPanelCoordinator.presentImportFilesPanel(using: viewModel)
            }
        }
        .keyboardShortcut("i", modifiers: [.command])
        .disabled(viewModel.loadingState != .ready)
    }
}
