import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'screens/camera_blend_screen.dart';
import 'state/app_controller.dart';
import 'theme/app_theme.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
  ]);
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      systemNavigationBarColor: AppTheme.bgObsidian,
      systemNavigationBarIconBrightness: Brightness.light,
    ),
  );

  runApp(const LumenBlendApp());
}

class LumenBlendApp extends StatefulWidget {
  const LumenBlendApp({super.key});

  @override
  State<LumenBlendApp> createState() => _LumenBlendAppState();
}

class _LumenBlendAppState extends State<LumenBlendApp> {
  final AppController _controller = AppController();
  late final Future<void> _initFuture;

  @override
  void initState() {
    super.initState();
    _initFuture = _controller.initialize();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'LumenBlend · 自动溶图相机',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.darkTheme,
      builder: (context, child) {
        return LayoutBuilder(
          builder: (context, constraints) {
            if (constraints.maxWidth <= 560) {
              return child ?? const SizedBox.shrink();
            }
            final targetH = (constraints.maxHeight - 28).clamp(580.0, 920.0);
            final targetW = (targetH * (9.0 / 19.2)).clamp(360.0, 440.0);
            return ColoredBox(
              color: const Color(0xFF040508),
              child: Center(
                child: Container(
                  width: targetW,
                  height: targetH,
                  decoration: BoxDecoration(
                    color: AppTheme.bgObsidian,
                    borderRadius: BorderRadius.circular(34),
                    border: Border.all(
                      color: const Color(0x26FFFFFF),
                      width: 1.5,
                    ),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0xCC000000),
                        blurRadius: 48,
                        spreadRadius: 2,
                      ),
                    ],
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: MediaQuery(
                    data: MediaQuery.of(context).copyWith(
                      size: Size(targetW, targetH),
                      padding: const EdgeInsets.only(top: 10, bottom: 8),
                    ),
                    child: child ?? const SizedBox.shrink(),
                  ),
                ),
              ),
            );
          },
        );
      },
      home: FutureBuilder<void>(
        future: _initFuture,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const _BootstrapSplash();
          }
          if (snapshot.hasError) {
            return Scaffold(
              body: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    '初始化失败：${snapshot.error}',
                    style: const TextStyle(color: AppTheme.accentRose),
                  ),
                ),
              ),
            );
          }
          return CameraBlendScreen(controller: _controller);
        },
      ),
    );
  }
}

class _BootstrapSplash extends StatelessWidget {
  const _BootstrapSplash();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.bgObsidian,
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 60,
              height: 60,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: AppTheme.surfaceElevated,
                border: Border.all(
                  color: AppTheme.accentAmber.withValues(alpha: 0.65),
                  width: 1.5,
                ),
              ),
              child: const Icon(
                Icons.camera_rounded,
                color: AppTheme.accentAmber,
                size: 28,
              ),
            ),
            const SizedBox(height: 16),
            const Text(
              'LumenBlend',
              style: TextStyle(
                color: AppTheme.textPrimary,
                fontSize: 19,
                fontWeight: FontWeight.w700,
                letterSpacing: 1.2,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              '正在初始化光影引擎...',
              style: TextStyle(color: AppTheme.textSecondary, fontSize: 12),
            ),
            const SizedBox(height: 20),
            const SizedBox(
              width: 120,
              child: LinearProgressIndicator(
                minHeight: 2,
                color: AppTheme.accentAmber,
                backgroundColor: AppTheme.surfaceElevated,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
