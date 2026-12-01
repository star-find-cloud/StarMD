import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'probe_strings.dart';
import 'workspace_page.dart';

export 'experiment_page.dart' show resolveFixture;

void main() => runApp(const ProbeApp());

class ProbeApp extends StatefulWidget {
  const ProbeApp({super.key});

  @override
  State<ProbeApp> createState() => _ProbeAppState();
}

class _ProbeAppState extends State<ProbeApp> {
  Locale? _locale;

  @override
  Widget build(BuildContext context) {
    const surface = Color(0xfff7f8f5);
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      locale: _locale,
      localizationsDelegates: const [
        ProbeStrings.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: const [Locale('en'), Locale('zh')],
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xff356e69),
          surface: surface,
        ),
        scaffoldBackgroundColor: surface,
        appBarTheme: const AppBarTheme(backgroundColor: surface),
      ),
      home: WorkspacePage(
        preferredLocale: _locale,
        onLocaleChanged: (value) => setState(() => _locale = value),
      ),
    );
  }
}
