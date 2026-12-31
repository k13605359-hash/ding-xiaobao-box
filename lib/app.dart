import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/constants/app_meta.dart';
import 'core/network/proxy_config.dart';
import 'data/repositories/association_repository.dart';
import 'data/repositories/library_repository.dart';
import 'data/repositories/search_history_repository.dart';
import 'data/repositories/source_repository.dart';
import 'data/repositories/webdav_repository.dart';
import 'services/aggregate_search_service.dart';
import 'services/app_player_controller.dart';
import 'services/backup_service.dart';
import 'services/follow_update_service.dart';
import 'services/settings_service.dart';
import 'services/subtitle_service.dart';
import 'services/update_service.dart';
import 'services/vod_service.dart';
import 'services/webdav_service.dart';
import 'ui/shell/adaptive_home_shell.dart';
import 'ui/theme/app_theme.dart';
import 'ui/widgets/app_brand_logo.dart';

class DingXiaoBaoApp extends StatefulWidget {
  const DingXiaoBaoApp({
    super.key,
    required this.initialDisclaimerAccepted,
    this.enableNativePlayer = true,
    this.vodService,
    this.updateService,
    this.enableAutoUpdateCheck,
  });

  final bool initialDisclaimerAccepted;
  final bool enableNativePlayer;
  final VodService? vodService;
  final UpdateService? updateService;
  final bool? enableAutoUpdateCheck;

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
  late final FollowRepository _followRepository = FollowRepository();
  late final SearchHistoryRepository _searchHistoryRepository =
      SearchHistoryRepository();
  late final AssociationRepository _associationRepository =
      AssociationRepository();
  late final WebDavRepository _webDavRepository = WebDavRepository();
  late final WebDavService _webDavService = WebDavService();
  late final VodService _vodService = widget.vodService ?? VodService();
  late final AggregateSearchService _aggregateSearchService =
      AggregateSearchService(vodService: _vodService);
  late final FollowUpdateService _followUpdateService = FollowUpdateService(
    vodService: _vodService,
    follows: _followRepository,
    sources: _sourceRepository,
  );
  late final SubtitleService _subtitleService = SubtitleService();
  late final bool _ownsUpdateService = widget.updateService == null;
  late final UpdateService _updateService =
      widget.updateService ?? UpdateService();
  late final AppPlayerController _playerController = AppPlayerController(
    enableNativePlayer: widget.enableNativePlayer,
  );
  NetworkProxySettings? _lastObservedProxy;
  bool? _lastObservedCompatibleDecode;

  late final BackupService _backupService = BackupService(
    sourceRepository: _sourceRepository,
    favorites: _favoritesRepository,
    history: _historyRepository,
    settings: _settingsController,
    follows: _followRepository,
    associations: _associationRepository,
    searchHistory: _searchHistoryRepository,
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
      _followRepository.load(),
      _searchHistoryRepository.load(),
      _associationRepository.load(),
      _webDavRepository.load(),
    ]);
    if (!mounted) return;
    final activeId = _settingsController.activeSourceId;
    if (_sourceRepository.sources.isEmpty) {
      if (activeId != null) {
        await _settingsController.setActiveSourceId(null);
      }
    } else if (_sourceRepository.findById(activeId) == null) {
      await _settingsController.setActiveSourceId(
        _sourceRepository.sources.first.id,
      );
    }
    if (!mounted) return;
    await _playerController.setRate(_settingsController.playbackSpeed);
    if (!mounted) return;
    final initProxy = _settingsController.proxy;
    final initCompatDecode = _settingsController.compatibleDecodeMode;
    _lastObservedProxy = initProxy;
    _lastObservedCompatibleDecode = initCompatDecode;
    await _playerController.setCompatibleDecodeMode(initCompatDecode);
    if (!mounted) return;
    await _playerController.applyNetworkProxy();
    if (!mounted) return;
    _settingsController.addListener(_onSettingsChanged);
    if (_settingsController.proxy != initProxy ||
        _settingsController.compatibleDecodeMode != initCompatDecode) {
      _onSettingsChanged();
    }
  }

  void _onSettingsChanged() {
    final nextProxy = _settingsController.proxy;
    if (nextProxy != _lastObservedProxy) {
      // 立即记录已派发的最新目标配置，确保 A→B→A 快速切回时必触发新一轮 applyNetworkProxy（P1-A）。
      _lastObservedProxy = nextProxy;
      unawaited(_playerController.applyNetworkProxy());
    }
    final nextCompatDecode = _settingsController.compatibleDecodeMode;
    if (nextCompatDecode != _lastObservedCompatibleDecode) {
      _lastObservedCompatibleDecode = nextCompatDecode;
      unawaited(_playerController.setCompatibleDecodeMode(nextCompatDecode));
    }
  }

  @override
  void dispose() {
    _settingsController.removeListener(_onSettingsChanged);
    unawaited(_playerController.disposeOnce());
    _settingsController.dispose();
    _sourceRepository.dispose();
    _historyRepository.dispose();
    _favoritesRepository.dispose();
    _followRepository.dispose();
    _searchHistoryRepository.dispose();
    _associationRepository.dispose();
    _webDavRepository.dispose();
    if (_ownsUpdateService) {
      _updateService.dispose();
    }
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
    return ListenableBuilder(
      listenable: _settingsController,
      builder: (context, _) {
        return MaterialApp(
          title: _settingsController.displayAppName,
          debugShowCheckedModeBanner: false,
          themeMode: _settingsController.themeMode,
          theme: AppTheme.light(preset: _settingsController.themePreset),
          darkTheme: AppTheme.dark(
            preset: _settingsController.themePreset,
            oledPureBlack: _settingsController.oledPureBlack,
          ),
          home: _disclaimerAccepted
              ? AdaptiveHomeShell(
                  sourceRepository: _sourceRepository,
                  settingsController: _settingsController,
                  vodService: _vodService,
                  playerController: _playerController,
                  historyRepository: _historyRepository,
                  favoritesRepository: _favoritesRepository,
                  followRepository: _followRepository,
                  searchHistoryRepository: _searchHistoryRepository,
                  associationRepository: _associationRepository,
                  aggregateSearchService: _aggregateSearchService,
                  followUpdateService: _followUpdateService,
                  subtitleService: _subtitleService,
                  backupService: _backupService,
                  updateService: _updateService,
                  webDavRepository: _webDavRepository,
                  webDavService: _webDavService,
                  enableAutoUpdateCheck: widget.enableAutoUpdateCheck ??
                      (widget.updateService != null ||
                          widget.enableNativePlayer),
                )
              : DisclaimerGatePage(
                  settingsController: _settingsController,
                  onAccept: _acceptDisclaimer,
                ),
        );
      },
    );
  }
}

class DisclaimerGatePage extends StatelessWidget {
  const DisclaimerGatePage({
    super.key,
    required this.settingsController,
    required this.onAccept,
  });

  final AppSettingsController settingsController;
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
        child: LayoutBuilder(
          builder: (context, constraints) {
            final minHeight =
                (constraints.maxHeight - 48).clamp(0.0, double.infinity);
            return SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: minHeight),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 600),
                    child: Card(
                      child: Padding(
                        padding: const EdgeInsets.all(28),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              children: [
                                AppBrandLogo(
                                  settingsController: settingsController,
                                  size: 46,
                                ),
                                const SizedBox(width: 14),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        settingsController.displayAppName,
                                        style: theme.textTheme.headlineSmall
                                            ?.copyWith(
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        '${AppMeta.appEnglishName} · ${AppMeta.licenseName}',
                                        style:
                                            theme.textTheme.bodySmall?.copyWith(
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
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 12),
                            Container(
                              padding: const EdgeInsets.all(16),
                              decoration: BoxDecoration(
                                color: colorScheme.surfaceContainerHigh,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: colorScheme.outlineVariant,
                                ),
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
                                  icon:
                                      const Icon(Icons.check_rounded, size: 18),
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
            );
          },
        ),
      ),
    );
  }
}
