import SwiftUI

/// Library tab: search (your library or the Apple Music catalog), Up Next
/// from the current playlist, and recently played playlists.
@MainActor
struct LibraryPage: View {
    @ObservedObject var library: MusicLibraryService
    @ObservedObject var nowPlaying: NowPlayingService

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if library.searchEnabled { searchBar }
            if library.query.trimmingCharacters(in: .whitespaces).isEmpty {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 10) {
                        if library.upNextEnabled { upNextSection }
                        if library.playlistsEnabled { playlistsSection }
                    }
                }
            } else {
                resultsList
            }
        }
    }

    // MARK: Search

    private var searchBar: some View {
        HStack(spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.5))
                TextField(library.scope == .library ? "Search your library" : "Search Apple Music",
                          text: $library.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                    .onSubmit { library.submit() }
                if library.searching {
                    ProgressView().controlSize(.mini)
                } else if !library.query.isEmpty {
                    Button {
                        library.query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(Color.white.opacity(0.45))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(Capsule().fill(Color.white.opacity(0.1)))

            HStack(spacing: 2) {
                ForEach(MusicLibraryService.SearchScope.allCases, id: \.self) { scope in
                    let selected = library.scope == scope
                    Button {
                        library.scope = scope
                    } label: {
                        Text(scope.rawValue)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(selected ? 1 : 0.5))
                            .padding(.horizontal, 7)
                            .frame(height: 18)
                            .background(Capsule().fill(Color.white.opacity(selected ? 0.18 : 0)))
                    }
                    .buttonStyle(PressableStyle())
                }
            }
            .padding(2)
            .background(Capsule().fill(Color.white.opacity(0.06)))
        }
    }

    private var resultsList: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 3) {
                if library.results.isEmpty && !library.searching {
                    Text(library.scope == .library ? "No songs in your library match." : "No songs found.")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.white.opacity(0.5))
                        .padding(.top, 4)
                }
                ForEach(Array(library.results.enumerated()), id: \.element.id) { index, track in
                    Button {
                        library.play(track)
                    } label: {
                        trackRow(track, art: library.catalogArt[track.id],
                                 trailing: index == 0 ? "Return to play" : (track.storeURL != nil ? "Apple Music" : nil))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: Up next

    @ViewBuilder
    private var upNextSection: some View {
        if nowPlaying.info?.source == .spotify {
            note("Up Next, playlists and library search work with Apple Music. Spotify doesn't offer them to other apps.")
        } else if !library.musicRunning {
            note("Open Music to see Up Next and your recent playlists. Search works any time.")
        } else if !library.upNext.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                sectionTitle(library.upNextShuffled
                             ? "Up next from \(library.upNextPlaylist) · shuffle on, order may differ"
                             : "Up next from \(library.upNextPlaylist)")
                ForEach(library.upNext.prefix(4)) { track in
                    Button {
                        library.playFromCurrentPlaylist(track)
                    } label: {
                        trackRow(track, art: nil, trailing: nil)
                    }
                    .buttonStyle(.plain)
                }
            }
        } else if nowPlaying.info != nil {
            note("Nothing after this song in the current playlist.")
        }
    }

    // MARK: Playlists

    @ViewBuilder
    private var playlistsSection: some View {
        if !library.playlists.isEmpty || library.refreshingPlaylists {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    sectionTitle("Recent playlists")
                    if library.refreshingPlaylists {
                        ProgressView().controlSize(.mini)
                    }
                }
                HStack(spacing: 8) {
                    ForEach(library.playlists) { playlist in
                        Button {
                            library.play(playlist)
                        } label: {
                            VStack(spacing: 3) {
                                Group {
                                    if let art = library.playlistArt[playlist.id] {
                                        Image(nsImage: art).resizable().aspectRatio(contentMode: .fill)
                                    } else {
                                        ZStack {
                                            Color.white.opacity(0.1)
                                            Image(systemName: "music.note.list")
                                                .font(.system(size: 14))
                                                .foregroundStyle(Color.white.opacity(0.6))
                                        }
                                    }
                                }
                                .frame(width: 50, height: 50)
                                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                Text(playlist.name)
                                    .font(.system(size: 9))
                                    .foregroundStyle(Color.white.opacity(0.75))
                                    .lineLimit(1)
                                    .frame(width: 56)
                            }
                        }
                        .buttonStyle(PressableStyle())
                        .help("Play \(playlist.name)")
                    }
                }
            }
        }
    }

    // MARK: Pieces

    private func trackRow(_ track: MusicLibraryService.Track, art: NSImage?, trailing: String?) -> some View {
        HStack(spacing: 8) {
            if let art {
                Image(nsImage: art).resizable().aspectRatio(contentMode: .fill)
                    .frame(width: 22, height: 22)
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            } else {
                Image(systemName: track.storeURL != nil ? "music.note" : "play.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(Color.white.opacity(0.55))
                    .frame(width: 22, height: 22)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(track.name).font(.system(size: 11, weight: .medium)).lineLimit(1)
                Text(track.artist).font(.system(size: 9.5)).foregroundStyle(Color.white.opacity(0.5)).lineLimit(1)
            }
            Spacer(minLength: 4)
            if let trailing {
                Text(trailing).font(.system(size: 9)).foregroundStyle(Color.white.opacity(0.4))
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.06)))
        .contentShape(Rectangle())
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(Color.white.opacity(0.6))
            .lineLimit(1)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(Color.white.opacity(0.55))
            .fixedSize(horizontal: false, vertical: true)
    }
}
