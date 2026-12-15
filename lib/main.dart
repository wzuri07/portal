import 'package:flutter/material.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:media_kit/media_kit.dart';
import 'package:provider/provider.dart';

import 'edition.dart';
import 'extensions/register.dart';
import 'screens/home_screen.dart';
import 'screens/pair_screen.dart';
import 'state/app_state.dart';
import 'theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Videos: motor mpv. Música: sigue sonando en segundo plano con controles
  // en la notificación y la pantalla de bloqueo.
  MediaKit.ensureInitialized();
  registerExtensions();
  await JustAudioBackground.init(
    androidNotificationChannelId: '${Edition.appId}.musica',
    androidNotificationChannelName: 'Música',
    androidNotificationOngoing: true,
  );
  runApp(
    ChangeNotifierProvider(
      create: (_) => AppState()..init(),
      child: const App(),
    ),
  );
}

class App extends StatelessWidget {
  const App({super.key});

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final Widget home;
    if (!state.ready) {
      home = const Scaffold(body: Center(child: CircularProgressIndicator()));
    } else if (state.paired) {
      home = const HomeScreen();
    } else {
      home = const PairScreen();
    }
    return MaterialApp(
      title: 'Biblioteca',
      debugShowCheckedModeBanner: false,
      theme: buildDarkTheme(accentSeed: state.backgroundAccentSeed),
      darkTheme: buildDarkTheme(accentSeed: state.backgroundAccentSeed),
      themeMode: ThemeMode.dark,
      home: home,
    );
  }
}
