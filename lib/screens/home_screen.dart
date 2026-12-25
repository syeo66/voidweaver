import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/app_state.dart';
import '../services/audio_player_service.dart';
import '../widgets/credentials_banner.dart';
import '../widgets/playback_error_listener.dart';
import '../widgets/album_list.dart';
import '../widgets/now_playing_view.dart';
import '../widgets/player_controls.dart';
import '../widgets/random_songs_button.dart';
import '../widgets/sleep_timer_dialog.dart';
import '../widgets/sync_status_indicator.dart';
import '../widgets/error_boundary.dart';
import 'settings_screen.dart';
import 'search_screen.dart';
import 'artist_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  static const int _artistsTabIndex = 1;
  static const int _nowPlayingTabIndex = 2;

  // The tabs, in the bottom bar or, in landscape, the rail at the side
  static const _tabs = [
    (icon: Icons.library_music, label: 'Albums'),
    (icon: Icons.person, label: 'Artists'),
    (icon: Icons.music_note, label: 'Now Playing'),
  ];

  int _currentIndex = 0;

  // Artists is built on its first visit (it loads the whole artist list),
  // then kept. Now Playing is built at once: its playlist must already be
  // listening when the first tap asks it to scroll.
  bool _artistsOpened = false;

  // Incremented whenever the 'Now Playing' tab is tapped so the playlist
  // scrolls to the current track, even if the tab is already selected.
  final ValueNotifier<int> _scrollToCurrentTrackRequest = ValueNotifier(0);

  @override
  void dispose() {
    _scrollToCurrentTrackRequest.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Selector<AppState, AudioPlayerService?>(
      selector: (context, appState) => appState.audioPlayerService,
      builder: (context, player, child) =>
          PlaybackErrorListener(player: player, child: child!),
      child: _buildScaffold(context),
    );
  }

  void _selectTab(int index) {
    setState(() {
      _currentIndex = index;
      if (index == _artistsTabIndex) _artistsOpened = true;
    });
    if (index == _nowPlayingTabIndex) {
      _scrollToCurrentTrackRequest.value++;
    }
  }

  Widget _buildScaffold(BuildContext context) {
    // A phone in landscape has little height: the tabs go to the side
    final isLandscape =
        MediaQuery.of(context).orientation == Orientation.landscape;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Voidweaver'),
        actions: [
          const SyncStatusIndicator(),
          IconButton(
            icon: const Icon(Icons.search),
            tooltip: 'Search',
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (context) => const SearchScreen(),
                ),
              );
            },
          ),
          const RandomSongsButton(),
          const SleepTimerButton(),
          PopupMenuButton(
            icon: const Icon(Icons.more_vert),
            onSelected: (value) {
              if (value == 'logout') {
                unawaited(_confirmLogout());
              } else if (value == 'settings') {
                Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (context) => const SettingsScreen(),
                  ),
                );
              }
            },
            itemBuilder: (context) => const [
              PopupMenuItem(
                value: 'settings',
                child: Row(
                  children: [
                    Icon(Icons.settings),
                    SizedBox(width: 8),
                    Text('Settings'),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'logout',
                child: Row(
                  children: [
                    Icon(Icons.logout),
                    SizedBox(width: 8),
                    Text('Logout'),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
      body: Row(
        children: [
          if (isLandscape) ...[
            // Its labels grow only so far, like a bottom bar's: it takes its
            // width from the content
            MediaQuery.withClampedTextScaling(
              maxScaleFactor: 1.3,
              child: NavigationRail(
                selectedIndex: _currentIndex,
                onDestinationSelected: _selectTab,
                labelType: NavigationRailLabelType.all,
                // With large text they can be taller than the screen
                scrollable: true,
                destinations: [
                  for (final tab in _tabs)
                    NavigationRailDestination(
                      icon: Icon(tab.icon),
                      label: Text(tab.label),
                    ),
                ],
              ),
            ),
            const VerticalDivider(width: 1),
          ],
          // Keyed, so the tabs keep their state when the rail comes and goes
          Expanded(
            key: const ValueKey('content'),
            // For the bottom inset in landscape, where no bar takes it
            child: SafeArea(
              top: false,
              left: false,
              child: Column(
                children: [
                  const CredentialsBanner(),
                  Expanded(
                    child: IndexedStack(
                      index: _currentIndex,
                      children: [
                        const AlbumList().withErrorBoundary(
                          errorMessage:
                              'Failed to load albums. Please try refreshing.',
                        ),
                        if (_artistsOpened)
                          ArtistScreen(
                            isShown: _currentIndex == _artistsTabIndex,
                          ).withErrorBoundary(
                            errorMessage: 'Failed to load artists. Please try refreshing.',
                          )
                        else
                          const SizedBox.shrink(),
                        ErrorBoundary(
                          errorMessage: 'Failed to load now playing screen.',
                          child: _buildNowPlayingScreen(),
                        ),
                      ],
                    ),
                  ),
                  Consumer<AppState>(
                    builder: (context, appState, child) {
                      if (appState.audioPlayerService == null) {
                        return const SizedBox.shrink();
                      }
                      return ChangeNotifierProvider.value(
                        value: appState.audioPlayerService!,
                        child: const PlayerControls().withErrorBoundary(
                          errorMessage: 'Player controls encountered an error.',
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
      bottomNavigationBar: isLandscape
          ? null
          : BottomNavigationBar(
              type: BottomNavigationBarType.fixed,
              currentIndex: _currentIndex,
              onTap: _selectTab,
              items: [
                for (final tab in _tabs)
                  BottomNavigationBarItem(
                    icon: Icon(tab.icon),
                    label: tab.label,
                  ),
              ],
            ),
    );
  }

  /// Asks before logging out, which removes the credentials and the server's
  /// data, including plays that haven't been scrobbled yet.
  Future<void> _confirmLogout() async {
    final appState = context.read<AppState>();
    final pending = appState.pendingScrobbles;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Log out?'),
        content: Text(
          [
            'You will have to log in again. Settings are kept.',
            if (pending == 1)
              '1 play hasn\'t been sent to the server yet and will be lost.'
            else if (pending > 1)
              '$pending plays haven\'t been sent to the server yet and will be lost.',
          ].join('\n\n'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Log out'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) await appState.clearConfiguration();
  }

  Widget _buildNowPlayingScreen() {
    return Consumer<AppState>(
      builder: (context, appState, child) {
        if (appState.audioPlayerService == null) {
          return const Center(child: Text('No audio player available'));
        }

        return ChangeNotifierProvider.value(
          value: appState.audioPlayerService!,
          child: NowPlayingView(
            appState: appState,
            scrollToCurrentTrackRequest: _scrollToCurrentTrackRequest,
          ),
        );
      },
    );
  }
}
