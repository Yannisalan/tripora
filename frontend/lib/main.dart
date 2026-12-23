import 'dart:async';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import '../services/auth_service.dart';
import 'core/auth/auth_guard.dart';
import 'core/auth/login_gate.dart';
import '../services/notification_service.dart';
import 'core/preferences/app_preferences.dart';
import 'core/security/legacy_storage_cleanup.dart';
import 'core/theme/app_theme.dart';
import 'core/utils/route_tracker.dart';
import 'routes/app_routes.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  FlutterError.onError = (details) {
    FlutterError.dumpErrorToConsole(details, forceReport: true);
  };

  final prefs = AppPreferences.instance;

  await prefs.load();
  unawaited(prefs.ensureRates());

  // Delete the shared admin token that the removed admin UI stored in
  // plain storage (localStorage on the web).
  await LegacyStorageCleanup.run();

  // Make the system status bar transparent so the app's own header shows
  // through (Android otherwise draws its opaque theme bar as a black gap
  // above the light header). Applied before the first frame; the root
  // AnnotatedRegion below keeps it in sync when the theme changes.
  final themeMode = AppPreferences.instance.themeMode;
  final platformBrightness =
      WidgetsBinding.instance.platformDispatcher.platformBrightness;
  final useDarkChrome = themeMode == ThemeMode.dark ||
      (themeMode == ThemeMode.system &&
          platformBrightness == Brightness.dark);

  SystemChrome.setSystemUIOverlayStyle(
    useDarkChrome
        ? AppTheme.darkSystemUiOverlayStyle
        : AppTheme.lightSystemUiOverlayStyle,
  );

  // Guest-first: the app always opens on Home. The stored session is only
  // read so the UI can decide what to show — never to force a login wall.
  var isLoggedIn = false;
  final authService = AuthService();

  try {
    isLoggedIn = await authService.hasStoredSession();
  } catch (_) {
    isLoggedIn = false;
  }

  // Restore the session in the background so launch is never blocked on the
  // network. If the short-lived access token has already expired it is
  // renewed silently; a transient failure keeps the user signed in.
  if (isLoggedIn) {
    unawaited(authService.ensureFreshSession());
  }

  // Deep link / page refresh: if a guest lands directly on a protected route
  // (e.g. /planner, /trips, /profile), route them through Login and remember
  // the destination so they continue there after signing in.
  var initialRoute = AppRoutes.home;

  if (!isLoggedIn) {
    final requested = PlatformDispatcher.instance.defaultRouteName;

    if (LoginGate.isProtected(requested)) {
      LoginGate.setReturnTo(requested);
      initialRoute = AppRoutes.login;
    }
  }

  runApp(TriporaApp(initialRoute: initialRoute));

  // After the first frame: loading the time-zone database and registering
  // the plugin are not needed to show the app, and every NotificationService
  // method initializes on demand anyway.
  WidgetsBinding.instance.addPostFrameCallback((_) {
    unawaited(
      NotificationService.instance.init().catchError((Object error) {
        debugPrint('NOTIFICATION INIT ERROR: $error');
      }),
    );
  });
}

class TriporaApp extends StatefulWidget {
  const TriporaApp({
    super.key,
    this.themeMode,
    this.initialRoute = AppRoutes.home,
  });

  /// Allows an external settings screen to control light/dark/system.
  /// When null the app follows the system brightness.
  final ThemeMode? themeMode;

  final String initialRoute;

  @override
  State<TriporaApp> createState() => _TriporaAppState();
}

class _TriporaAppState extends State<TriporaApp> {
  final RouteTrackingObserver _routeTracker = RouteTrackingObserver();

  @override
  Widget build(BuildContext context) {
    // Rebuild the whole tree (locale, delegates) the instant the language
    // or currency preference changes.
    return ListenableBuilder(
      listenable: AppPreferences.instance,
      builder: (context, _) {
        final resolvedThemeMode =
            widget.themeMode ?? AppPreferences.instance.themeMode;
        return MaterialApp(
          debugShowCheckedModeBanner: false,
          title: 'Tripora',
          theme: AppTheme.lightTheme,
          darkTheme: AppTheme.darkTheme,
          themeMode: resolvedThemeMode,

          // Keep the transparent status bar + icon brightness in sync with
          // the active theme (light -> dark icons, dark -> light icons),
          // even when no AppBar is present.
          builder: (context, child) {
            final isDark =
                Theme.of(context).brightness == Brightness.dark;
            return AnnotatedRegion<SystemUiOverlayStyle>(
              value: isDark
                  ? AppTheme.darkSystemUiOverlayStyle
                  : AppTheme.lightSystemUiOverlayStyle,
              child: child ?? const SizedBox.shrink(),
            );
          },

          initialRoute: widget.initialRoute,
          routes: AppRoutes.routes,
          onUnknownRoute: AppRoutes.unknownRoute,
          navigatorObservers: [_routeTracker],
          navigatorKey: AuthGuard.navigatorKey,
          locale: AppPreferences.instance.locale,
          supportedLocales: AppPreferences.validLanguages
              .map((code) => Locale(code))
              .toList(),
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
        );
      },
    );
  }
}
