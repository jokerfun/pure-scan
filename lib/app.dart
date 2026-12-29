import 'package:flutter/material.dart';

import 'screens/home_screen.dart';
import 'state/app_controller.dart';
import 'theme/app_theme.dart';

class PureScanApp extends StatefulWidget {
  const PureScanApp({super.key, this.controller});

  final AppController? controller;

  @override
  State<PureScanApp> createState() => _PureScanAppState();
}

class _PureScanAppState extends State<PureScanApp> {
  late final AppController _controller;
  late final bool _ownsController;

  @override
  void initState() {
    super.initState();
    _ownsController = widget.controller == null;
    _controller = widget.controller ?? AppController();
    _controller.initialize();
  }

  @override
  void dispose() {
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
          theme: AppTheme.light(),
          darkTheme: AppTheme.dark(),
          themeMode: _controller.themeMode,
          home: HomeScreen(controller: _controller),
        );
      },
    );
  }
}
