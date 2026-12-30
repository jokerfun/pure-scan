import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'screens/home_screen.dart';
import 'state/app_controller.dart';
import 'theme/app_theme.dart';

class LocalScanApp extends StatefulWidget {
  const LocalScanApp({super.key, this.controller});

  final AppController? controller;

  @override
  State<LocalScanApp> createState() => _LocalScanAppState();
}

/// Backwards-compatible alias for existing tests/imports.
typedef PureScanApp = LocalScanApp;

class _LocalScanAppState extends State<LocalScanApp>
    with WidgetsBindingObserver {
  late final AppController _controller;
  late final bool _ownsController;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _ownsController = widget.controller == null;
    _controller = widget.controller ?? AppController();
    _controller.initialize();
  }

  @override
  void didChangeLocales(List<Locale>? locales) {
    if (_controller.languageMode == AppLanguageMode.system && mounted) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (_ownsController) {
      _controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        return MaterialApp(
          title: _controller.strings.appName,
          debugShowCheckedModeBanner: false,
          locale: _controller.activeLocale,
          supportedLocales: const [
            Locale('zh', 'CN'),
            Locale('en', 'US'),
          ],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          theme: AppTheme.light(),
          darkTheme: AppTheme.dark(),
          themeMode: _controller.themeMode,
          home: HomeScreen(controller: _controller),
        );
      },
    );
  }
}
