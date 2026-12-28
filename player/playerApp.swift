//
//  playerApp.swift
//  player
//
//  Created by Phil Shapiro on 4/7/26.
//

import SwiftData
import SwiftUI

@main
struct playerApp: App {
    @State private var appState = AppState()

    init() {
        TrackDragOperation.installListDropBadge()
    }

    var body: some Scene {
        // Library window — the main/default window
        Window("Library", id: "library") {
            libraryContent
                .background(WindowAutosaver(name: "player-window-library"))
        }
        .restorationBehavior(.automatic)

        // Player window — now playing + preview controls
        Window("Player", id: "player") {
            playerContent
                .background(WindowAutosaver(name: "player-window-player"))
        }
        .defaultSize(width: 500, height: 300)
        .restorationBehavior(.automatic)

        // Cue point editor — one window per track
        WindowGroup("Cue Points", id: CueEditorView.windowID, for: UUID.self) { $trackID in
            if let trackID, let container = appState.modelContainer {
                CueEditorView(trackID: trackID)
                    .environment(appState)
                    .modelContainer(container)
            }
        }
        .defaultSize(width: 900, height: 320)
        .restorationBehavior(.disabled)

        // Playlist windows — one per playlist, opened by PersistentIdentifier
        WindowGroup("Playlist", id: "playlist", for: String.self) { $playlistID in
            if let playlistID {
                playlistContent(playlistID: playlistID)
                    .background(WindowAutosaver(name: "player-window-playlist-\(playlistID)"))
            } else {
                EmptyView()
            }
        }
        .restorationBehavior(.automatic)

        .commands {
            // Replace the auto-generated "New Playlist Window" with "New Playlist",
            // which creates a playlist first and then opens its window.
            CommandGroup(replacing: .newItem) {
                Button("New Playlist") {
                    guard let ctx = appState.modelContainer?.mainContext else { return }
                    let playlist = appState.playlistManager.createNewPlaylist(modelContext: ctx)
                    openWindow(id: "playlist", value: playlist.id.uuidString)
                }
                .keyboardShortcut("N", modifiers: [.command])
            }

            PlaylistCommands()

            // Override Edit > Find so Cmd+F focuses the Library search field
            // instead of opening Table's built-in find bar.
            CommandGroup(replacing: .textEditing) {
                Button("Find…") {
                    NotificationCenter.default.post(name: .focusLibrarySearch, object: nil)
                }
                .keyboardShortcut("f", modifiers: .command)
            }

            // Window commands
            CommandGroup(after: .newItem) {
                Button("Open Library") {
                    openWindow(id: "library")
                }
                .keyboardShortcut("L", modifiers: [.command])

                Button("Open Player") {
                    openWindow(id: "player")
                }
                .keyboardShortcut("P", modifiers: [.command, .option])

                Divider()

                Button("Toggle Performance Mode") {
                    appState.mode = appState.isPerformanceMode ? .curation : .performance
                }
                .keyboardShortcut("M", modifiers: [.command, .shift])
            }

            // Playback commands — global keyboard shortcuts
            CommandMenu("Playback") {
                Button("Play / Pause") {
                    appState.mainPlayback.togglePlayPause()
                }
                .keyboardShortcut(.space, modifiers: [])

                Button("Stop") {
                    appState.mainPlayback.stop()
                }
                .keyboardShortcut(".", modifiers: [.command])

                Divider()

                Button("Next Track") {
                    appState.mainPlayback.nextTrack()
                }
                .keyboardShortcut(.rightArrow, modifiers: [.command])

                Button("Previous Track") {
                    appState.mainPlayback.previousTrack()
                }
                .keyboardShortcut(.leftArrow, modifiers: [.command])

                Divider()

                Button("Seek Forward 5s") {
                    appState.mainPlayback.seek(to: appState.mainPlayback.currentTime + 5)
                }
                .keyboardShortcut(.rightArrow, modifiers: [.shift])

                Button("Seek Back 5s") {
                    appState.mainPlayback.seek(to: appState.mainPlayback.currentTime - 5)
                }
                .keyboardShortcut(.leftArrow, modifiers: [.shift])

                Divider()

                // Preview controls
                Button("Preview Play / Pause") {
                    appState.previewPlayback.togglePlayPause()
                }
                .keyboardShortcut(.space, modifiers: [.option])

                Button("Preview Stop") {
                    appState.previewPlayback.stop()
                }
                .keyboardShortcut(".", modifiers: [.command, .option])

                Divider()

                Button("Preview Seek Forward 5s") {
                    appState.previewPlayback.seek(to: appState.previewPlayback.currentTime + 5)
                }
                .keyboardShortcut(.rightArrow, modifiers: [.shift, .option])

                Button("Preview Seek Back 5s") {
                    appState.previewPlayback.seek(to: appState.previewPlayback.currentTime - 5)
                }
                .keyboardShortcut(.leftArrow, modifiers: [.shift, .option])
            }
        }
    }

    @Environment(\.openWindow) private var openWindow

    // MARK: - Conditional Content

    @ViewBuilder
    private var libraryContent: some View {
        if let container = appState.modelContainer {
            LibraryView()
                .environment(appState)
                .modelContainer(container)
        } else {
            WelcomeView()
                .environment(appState)
        }
    }

    @ViewBuilder
    private var playerContent: some View {
        if let container = appState.modelContainer {
            PlayerView()
                .environment(appState)
                .modelContainer(container)
        } else {
            WelcomeView()
                .environment(appState)
        }
    }

    @ViewBuilder
    private func playlistContent(playlistID: String) -> some View {
        if let container = appState.modelContainer {
            PlaylistWindowView(playlistID: playlistID)
                .environment(appState)
                .modelContainer(container)
        }
    }
}
