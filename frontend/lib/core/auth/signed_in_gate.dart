import 'package:flutter/material.dart';

import '../../screens/main_shell.dart';
import '../../services/auth_service.dart';
import '../design/glass/glass_surface.dart';
import '../design/glass/glass_tokens.dart';
import '../l10n/app_localizations.dart';
import '../l10n/auth_gate_strings.dart';
import '../theme/app_theme.dart';
import 'login_gate.dart';

/// Shows [child] only to a signed-in user. A guest gets a sign-in prompt in
/// its place, so [child] is never built and cannot send requests.
///
/// It reuses [LoginGate], not a second mechanism:
/// - as a shell tab ([tabIndex] set), Sign in calls [LoginGate.openTab], so
///   the user returns to the same tab after login (like My Trips and
///   Profile);
/// - as a pushed route ([route] set), Sign in calls [LoginGate.open], so
///   the user continues to that route, with its [routeArguments], after
///   login.
///
/// The session is read from the same source as every other gate
/// ([AuthService.isLoggedIn]). It is read when the gate is built and, for a
/// tab, again every time the tab is selected. Login and logout both re-root
/// the app, which rebuilds the shell, so the state cannot go stale.
class SignedInGate extends StatefulWidget {
  const SignedInGate({
    super.key,
    required this.child,
    required this.titleKey,
    this.icon = Icons.lock_outline_rounded,
    this.tabIndex,
    this.route,
    this.routeArguments,
  }) : assert(
          (tabIndex == null) != (route == null),
          'Pass exactly one of tabIndex or route.',
        );

  final Widget child;

  /// `gate.*` key for the prompt title (see [AuthGateStrings]).
  final String titleKey;
  final IconData icon;
  final int? tabIndex;
  final String? route;
  final Object? routeArguments;

  @override
  State<SignedInGate> createState() => _SignedInGateState();
}

class _SignedInGateState extends State<SignedInGate> {
  /// null while the (local, fast) session check runs.
  bool? _signedIn;

  @override
  void initState() {
    super.initState();
    _check();
    if (widget.tabIndex != null) {
      MainShell.currentIndex.addListener(_onTabChanged);
    }
  }

  @override
  void dispose() {
    if (widget.tabIndex != null) {
      MainShell.currentIndex.removeListener(_onTabChanged);
    }
    super.dispose();
  }

  void _onTabChanged() {
    if (MainShell.currentIndex.value == widget.tabIndex) {
      _check();
    }
  }

  Future<void> _check() async {
    var signedIn = false;
    try {
      signedIn = await AuthService().isLoggedIn();
    } catch (_) {
      signedIn = false;
    }
    if (!mounted || signedIn == _signedIn) return;
    setState(() => _signedIn = signedIn);
  }

  void _signIn() {
    final tab = widget.tabIndex;
    if (tab != null) {
      LoginGate.openTab(context, tabIndex: tab);
    } else {
      LoginGate.open(
        context,
        route: widget.route!,
        arguments: widget.routeArguments,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final signedIn = _signedIn;

    if (signedIn == true) return widget.child;

    // Unknown yet: show nothing rather than flash the gated screen.
    if (signedIn == null) {
      return const Scaffold(
        key: Key('signed-in-gate-checking'),
        backgroundColor: Colors.transparent,
      );
    }

    return _buildPrompt(context);
  }

  Widget _buildPrompt(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isRoute = widget.route != null;

    return Scaffold(
      key: const Key('signed-in-gate-prompt'),
      backgroundColor: Colors.transparent,
      appBar: isRoute
          ? AppBar(
              backgroundColor: Colors.transparent,
              elevation: 0,
              scrolledUnderElevation: 0,
            )
          : null,
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: GlassSurface(
              variant: GlassVariant.card,
              borderRadius: BorderRadius.circular(GlassRadius.lg),
              padding: const EdgeInsets.all(28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 64,
                    height: 64,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: scheme.primary.withValues(alpha: 0.12),
                      shape: BoxShape.circle,
                    ),
                    child: ExcludeSemantics(
                      child: Icon(
                        widget.icon,
                        size: 30,
                        color: scheme.primary,
                      ),
                    ),
                  ),
                  const SizedBox(height: 20),
                  Text(
                    context.trAuthGate(widget.titleKey),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontFamily: 'Noto Serif',
                      fontSize: 24,
                      fontWeight: FontWeight.w600,
                      color: context.headingColor,
                    ),
                  ),
                  const SizedBox(height: 24),
                  SizedBox(
                    width: double.infinity,
                    height: 50,
                    child: FilledButton.icon(
                      key: const Key('signed-in-gate-sign-in'),
                      onPressed: _signIn,
                      style: FilledButton.styleFrom(
                        backgroundColor: context.brandFill,
                        foregroundColor: context.onBrandFill,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                      icon: const Icon(Icons.login_outlined, size: 19),
                      label: Text(
                        context.tr('home.signIn'),
                        style: const TextStyle(
                          fontFamily: 'Manrope',
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
