import 'dart:async';

import 'package:flutter/material.dart';

import 'ui/app_controller.dart';
import 'ui/screens/cockpit_screen.dart';
import 'ui/theme/cockpit_theme.dart';

/// Root widget owning [AppController] lifecycle and [AppLifecycleListener].
class VoltRevApp extends StatefulWidget {
  const VoltRevApp({this.controller, super.key});

  /// Optional externally constructed controller (used in widget tests).
  final AppController? controller;

  @override
  State<VoltRevApp> createState() => _VoltRevAppState();
}

class _VoltRevAppState extends State<VoltRevApp> {
  late final AppController _controller;
  late final bool _ownsController;
  late final AppLifecycleListener _lifecycleListener;

  @override
  void initState() {
    super.initState();
    _ownsController = widget.controller == null;
    _controller = widget.controller ?? AppController();
    _lifecycleListener = AppLifecycleListener(
      onResume: () => unawaited(_controller.onAppResumed()),
      onDetach: () {
        if (_ownsController) {
          unawaited(_controller.dispose());
        }
      },
    );
    unawaited(_controller.start());
  }

  @override
  void dispose() {
    _lifecycleListener.dispose();
    if (_ownsController) {
      unawaited(_controller.dispose());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'VoltRev',
      debugShowCheckedModeBanner: false,
      theme: CockpitTheme.buildThemeData(),
      home: CockpitScreen(controller: _controller),
    );
  }
}
