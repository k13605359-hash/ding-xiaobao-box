import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/constants/app_meta.dart';
import 'data/repositories/library_repository.dart';
import 'data/repositories/source_repository.dart';
import 'services/app_player_controller.dart';
import 'services/backup_service.dart';
import 'services/settings_service.dart';
import 'services/vod_service.dart';
import 'ui/shell/adaptive_home_shell.dart';

class DingXiaoBaoApp extends StatefulWidget {
  const DingXiaoBaoApp({
    super.key,
    required this.initialDisclaimerAccepted,
    this.enableNativePlayer = true,
  });

  final bool initialDisclaimerAccepted;
  final bool enableNativePlayer;

  @override
  State<DingXiaoBaoApp> createState() => _DingXiaoBaoAppState();
}

class _DingXiaoBaoAppState extends State<DingXiaoBaoApp> {
  late bool _disclaimerAccepted = widget.initialDisclaimerAccepted;
  late final AppSettingsController _settingsController =
      AppSettingsController();
  late final SourceRepository _sourceRepository = SourceRepository();
  late final WatchHistoryRepository _historyRepository =
      WatchHistoryRepository();
  late final FavoritesRepository _favoritesRepository = FavoritesRepository();
  late final VodService _vodService = VodService();
  late final AppPlayerController _playerController = AppPlayerController(
    enableNativePlayer: widget.enableNativePlayer,
  );
  late final BackupService _backupService = BackupService(
    sourceRepository: _sourceRepository,
    favorites: _favoritesRepository,
    history: _historyRepository,
    settings: _settingsController,
  );

  @override
  void initState() {
    super.initState();
    unawaited(_loadInitialState());
  }

  Future<void> _loadInitialState() async {
    await Future.wait([
      _settingsController.load(),
      _sourceRepository.load(),
      _historyRepository.load(),
      _favoritesRepository.load(),
    ]);
    await _playerController.setRate(_settingsController.playbackSpeed);
  }

  @override
  void dispose() {
    unawaited(_playerController.disposeOnce());
    _settingsController.dispose();
    _sourceRepository.dispose();
    _historyRepository.dispose();
    _favoritesRepository.dispose();
    super.dispose();
  }

  Future<void> _acceptDisclaimer() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppMeta.disclaimerPrefsKey, true);
    if (!mounted) {
      return;
    }
    setState(() {
      _disclaimerAccepted = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    const seedColor = Color(0xFF2B6CB0);
    final darkScheme = ColorScheme.fromSeed(
      seedColor: seedColor,
      brightness: Brightness.dark,
    );
    final lightScheme = ColorScheme.fromSeed(
      seedColor: seedColor,
      brightness: Brightness.light,
    );

    return ListenableBuilder(
      listenable: _settingsController,
      builder: (context, _) {
        return MaterialApp(
          title: AppMeta.appName,
          debugShowCheckedModeBanner: false,
          themeMode: _settingsController.themeMode,
          theme: ThemeData(
            useMaterial3: true,
            colorScheme: lightScheme,
            scaffoldBackgroundColor: const Color(0xFFF5F7FB),
            cardTheme: CardThemeData(
              color: Colors.white,
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: BorderSide(
                  color: lightScheme.outlineVariant.withValues(alpha: 0.7),
                ),
              ),
            ),
          ),
          darkTheme: ThemeData(
            useMaterial3: true,
            colorScheme: darkScheme,
            scaffoldBackgroundColor: const Color(0xFF0E131B),
            cardTheme: CardThemeData(
              color: const Color(0xFF151C26),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: const BorderSide(color: Color(0xFF243041)),
              ),
            ),
          ),
          home: _disclaimerAccepted
              ? AdaptiveHomeShell(
                  sourceRepository: _sourceRepository,
                  settingsController: _settingsController,
                  vodService: _vodService,
                  playerController: _playerController,
                  historyRepository: _historyRepository,
                  favoritesRepository: _favoritesRepository,
                  backupService: _backupService,
                )
              : DisclaimerGatePage(onAccept: _acceptDisclaimer),
        );
      },
    );
  }
}

class DisclaimerGatePage extends StatelessWidget {
  const DisclaimerGatePage({super.key, required this.onAccept});

  final Future<void> Function() onAccept;

  Future<void> _exitApplication() async {
    if (!kIsWeb &&
        (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
      await ServicesBinding.instance.exitApplication(AppExitType.required);
      return;
    }
    await SystemNavigator.pop();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 600),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(28),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 44,
                            height: 44,
                            decoration: BoxDecoration(
                              color: colorScheme.primaryContainer,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Icon(
                              Icons.play_circle_outline_rounded,
                              color: colorScheme.onPrimaryContainer,
                              size: 26,
                            ),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  AppMeta.appName,
                                  style:
                                      theme.textTheme.headlineSmall?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  '${AppMeta.appEnglishName} · ${AppMeta.licenseName}',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 20),
                      Text(
                        '开源合规免责声明',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: colorScheme.surfaceContainerHighest.withValues(
                            alpha: 0.45,
                          ),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          AppMeta.complianceDisclaimerText,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            height: 1.65,
                          ),
                        ),
                      ),
                      const SizedBox(height: 24),
                      Wrap(
                        alignment: WrapAlignment.end,
                        spacing: 12,
                        runSpacing: 10,
                        children: [
                          OutlinedButton(
                            onPressed: _exitApplication,
                            child: const Text('不同意并退出'),
                          ),
                          FilledButton.icon(
                            onPressed: onAccept,
                            icon: const Icon(Icons.check_rounded, size: 18),
                            label: const Text('我已阅读并同意'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
