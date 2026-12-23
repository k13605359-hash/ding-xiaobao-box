import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app.dart';
import 'core/constants/app_meta.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();

  final prefs = await SharedPreferences.getInstance();
  final accepted = prefs.getBool(AppMeta.disclaimerPrefsKey) ?? false;

  runApp(
    DingXiaoBaoApp(
      initialDisclaimerAccepted: accepted,
      enableNativePlayer: true,
    ),
  );
}
