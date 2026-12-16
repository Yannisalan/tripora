import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/auth/login_gate.dart';
import '../../core/design/glass/glass_background.dart';
import '../../core/design/glass/glass_surface.dart';
import '../../core/design/glass/glass_tokens.dart';
import '../../core/l10n/app_localizations.dart';
import '../../core/l10n/verify_resend_strings.dart';
import '../../core/theme/app_theme.dart';
import '../../routes/app_routes.dart';
import '../../services/auth_service.dart';
import '../../widgets/gradient_button.dart';

/// "Verify your email" step shown after registration, after signing in to
/// an unverified account, and whenever the backend answers
/// `403 email_unverified`.
///
/// Verification needs a signed-in session (password + inbox). Whether the
/// address is verified is always decided by the server's response; the app
/// never stores its own "verified" flag.
class VerifyEmailScreen extends StatefulWidget {
  const VerifyEmailScreen({
    super.key,
    this.email,
    this.codeJustSent = true,
    this.authService,
  });

  /// Address shown in the instructions (display only).
  final String? email;

  /// True right after registration, when the server has just sent a code
  /// and its own 60 s resend cooldown is running: the button starts locked
  /// for the same 60 s. When the screen is reached later (sign-in, a 403
  /// `email_unverified`, app restart) the button starts enabled and the
  /// server decides: a 429 answer locks it for the time the server gives.
  final bool codeJustSent;

  /// Injected in tests; defaults to the real service.
  final AuthService? authService;

  @override
  State<VerifyEmailScreen> createState() => _VerifyEmailScreenState();
}

class _VerifyEmailScreenState extends State<VerifyEmailScreen> {
  late final AuthService _authService = widget.authService ?? AuthService();
  final _formKey = GlobalKey<FormState>();
  final TextEditingController _codeController = TextEditingController();

  bool _isVerifying = false;
  bool _isResending = false;
  String? _errorMessage;
  String? _infoMessage;
  String? _email;

  /// Seconds until "send a new code" is allowed again (client mirror of the
  /// server's cooldown; the server enforces it regardless).
  int _cooldown = 0;
  Timer? _timer;

  /// Client-side resend cooldown after a successful send, matching the
  /// server's VERIFY_RESEND_COOLDOWN_SECONDS.
  static const int resendCooldownSeconds = 60;

  @override
  void initState() {
    super.initState();
    _email = widget.email;
    if (widget.codeJustSent) {
      _startCooldown(resendCooldownSeconds);
    }
    if (_email == null || _email!.isEmpty) {
      _loadEmail();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _codeController.dispose();
    super.dispose();
  }

  Future<void> _loadEmail() async {
    try {
      final decoded = await _authService.getCurrentUser();
      final user = Map<String, dynamic>.from(decoded['user'] as Map);
      if (!mounted) return;
      if (user['emailVerified'] == true) {
        _finish(alreadyVerified: true);
        return;
      }
      setState(() => _email = user['email']?.toString());
    } catch (_) {
      // Not signed in any more: verification needs a session.
      if (!mounted) return;
      Navigator.of(context).pushNamedAndRemoveUntil(
        AppRoutes.login,
        (route) => false,
      );
    }
  }

  void _startCooldown(int seconds) {
    _timer?.cancel();
    setState(() => _cooldown = seconds);
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_cooldown <= 1) {
        timer.cancel();
        setState(() => _cooldown = 0);
      } else {
        setState(() => _cooldown -= 1);
      }
    });
  }

  Future<void> _verify() async {
    FocusScope.of(context).unfocus();
    if (!_formKey.currentState!.validate()) return;

    setState(() {
      _isVerifying = true;
      _errorMessage = null;
      _infoMessage = null;
    });

    try {
      await _authService.verifyEmail(_codeController.text);
      if (!mounted) return;
      _finish();
    } on EmailVerificationException catch (error) {
      if (!mounted) return;
      if (error.code == 'unauthorized') {
        Navigator.of(context).pushNamedAndRemoveUntil(
          AppRoutes.login,
          (route) => false,
        );
        return;
      }
      setState(() {
        _isVerifying = false;
        _errorMessage = error.code == 'code_expired'
            ? context.tr('verify.expired')
            : error.message;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _isVerifying = false;
        _errorMessage =
            error.toString().replaceFirst('Exception: ', '').trim();
      });
    }
  }

  Future<void> _resend() async {
    // One request at a time: a second tap in the same frame (before the
    // disabled button is rebuilt) must not send a second request.
    if (_isResending || _cooldown > 0) return;

    setState(() {
      _isResending = true;
      _errorMessage = null;
      _infoMessage = null;
    });

    try {
      final result = await _authService.resendVerificationEmail();
      if (!mounted) return;
      if (result == ResendResult.alreadyVerified) {
        // Verified elsewhere (another device or tab): nothing was sent, so
        // no "code sent" message and no countdown; continue into the app.
        setState(() => _isResending = false);
        _finish(alreadyVerified: true);
        return;
      }
      // Only the newest code works (the server replaced the old one).
      _codeController.clear();
      setState(() {
        _isResending = false;
        _infoMessage = context.tr('verify.resent');
      });
      _startCooldown(resendCooldownSeconds);
    } on EmailVerificationException catch (error) {
      if (!mounted) return;
      if (error.code == 'unauthorized') {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(context.trResend('verifyResend.signInAgain')),
              behavior: SnackBarBehavior.floating,
            ),
          );
        Navigator.of(context).pushNamedAndRemoveUntil(
          AppRoutes.login,
          (route) => false,
        );
        return;
      }
      setState(() {
        _isResending = false;
        _errorMessage = _resendErrorText(error.code);
      });
      final retry = error.retryAfterSeconds;
      if (retry != null && retry > 0) {
        _startCooldown(retry);
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isResending = false;
        _errorMessage = context.trResend('verifyResend.failed');
      });
    }
  }

  /// User-facing text for a failed resend. `resend_cooldown` is not an
  /// error: the countdown on the button already says when to try again.
  String? _resendErrorText(String code) {
    switch (code) {
      case 'resend_cooldown':
        return null;
      case 'resend_limited':
      case 'rate_limited':
        return context.trResend('verifyResend.tooMany');
      case 'network':
        return context.trResend('verifyResend.network');
      default:
        return context.trResend('verifyResend.failed');
    }
  }

  String _resendLabel() {
    if (_isResending) return context.trResend('verifyResend.sending');
    if (_cooldown <= 0) return context.tr('verify.resend');
    if (_cooldown >= 120) {
      return context.trResend(
        'verifyResend.inMinutes',
        params: {'m': '${(_cooldown / 60).ceil()}'},
      );
    }
    return context.tr('verify.resendIn', params: {'s': '$_cooldown'});
  }

  void _finish({bool alreadyVerified = false}) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            context.tr(
              alreadyVerified ? 'verify.alreadyVerified' : 'verify.success',
            ),
          ),
          behavior: SnackBarBehavior.floating,
          backgroundColor:
              Theme.of(context).extension<AppStatusColors>()?.success ??
                  AppColors.success,
        ),
      );
    // Continue to whatever the user was trying to reach (or Home).
    LoginGate.apply(context);
  }

  Future<void> _useDifferentAccount() async {
    await _authService.logout();
    if (!mounted) return;
    Navigator.of(context).pushNamedAndRemoveUntil(
      AppRoutes.login,
      (route) => false,
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.triporaColors;
    final busy = _isVerifying || _isResending;

    return GlassBackground(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          elevation: 0,
          surfaceTintColor: Colors.transparent,
          automaticallyImplyLeading: false,
          title: Text(
            context.tr('verify.title'),
            style: TextStyle(
              fontWeight: FontWeight.w800,
              color: colors.textPrimary,
            ),
          ),
        ),
        body: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 400),
              child: Form(
                key: _formKey,
                child: GlassSurface(
                  padding: const EdgeInsets.all(24),
                  borderRadius: BorderRadius.circular(GlassRadius.lg),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Center(
                        child: Container(
                          width: 64,
                          height: 64,
                          decoration: BoxDecoration(
                            gradient: AppColors.brandGradient,
                            borderRadius: BorderRadius.circular(18),
                          ),
                          child: const Icon(
                            Icons.mark_email_read_outlined,
                            color: Colors.white,
                            size: 30,
                          ),
                        ),
                      ),
                      const SizedBox(height: 24),
                      Text(
                        context.tr('verify.title'),
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 24,
                          fontWeight: FontWeight.w800,
                          color: colors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        context.tr(
                          'verify.subtitle',
                          params: {'email': _email ?? ''},
                        ),
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 14, color: colors.textMuted),
                      ),
                      const SizedBox(height: 28),
                      TextFormField(
                        key: const Key('verifyEmailCode'),
                        controller: _codeController,
                        keyboardType: TextInputType.number,
                        textInputAction: TextInputAction.done,
                        enabled: !busy,
                        maxLength: 6,
                        autofillHints: const [AutofillHints.oneTimeCode],
                        inputFormatters: [
                          FilteringTextInputFormatter.digitsOnly,
                        ],
                        onFieldSubmitted: (_) => _verify(),
                        decoration: InputDecoration(
                          labelText: context.tr('verify.codeLabel'),
                          filled: true,
                          fillColor: colors.surface.withValues(alpha: 0.35),
                          prefixIcon: const Icon(Icons.pin_outlined),
                        ),
                        validator: (value) {
                          final v = (value ?? '').trim();
                          if (v.length != 6) {
                            return context.tr('verify.codeInvalid');
                          }
                          return null;
                        },
                      ),
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton(
                          key: const Key('verifyEmailResend'),
                          onPressed:
                              (busy || _cooldown > 0) ? null : _resend,
                          child: Text(_resendLabel()),
                        ),
                      ),
                      if (_errorMessage != null) ...[
                        const SizedBox(height: 4),
                        Semantics(
                          liveRegion: true,
                          child: Text(
                            _errorMessage!,
                            key: const Key('verifyEmailError'),
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.error,
                            ),
                          ),
                        ),
                      ],
                      if (_infoMessage != null) ...[
                        const SizedBox(height: 4),
                        Semantics(
                          liveRegion: true,
                          child: Text(
                            _infoMessage!,
                            key: const Key('verifyEmailInfo'),
                            textAlign: TextAlign.center,
                            style: TextStyle(color: colors.textSecondary),
                          ),
                        ),
                      ],
                      const SizedBox(height: 20),
                      SizedBox(
                        height: 52,
                        child: GradientButton(
                          onPressed: busy ? null : _verify,
                          height: 52,
                          child: _isVerifying
                              ? const SizedBox(
                                  width: 22,
                                  height: 22,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : Text(context.tr('verify.submit')),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        context.tr('verify.checkSpam'),
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 12, color: colors.textMuted),
                      ),
                      const SizedBox(height: 8),
                      TextButton(
                        onPressed: busy ? null : _useDifferentAccount,
                        child: Text(context.tr('verify.useDifferentAccount')),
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
