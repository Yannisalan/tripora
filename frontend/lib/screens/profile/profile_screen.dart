import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/auth/login_gate.dart';
import '../../core/l10n/app_localizations.dart';
import '../../core/design/glass/glass_surface.dart';
import '../../core/design/glass/glass_tokens.dart';
import '../../core/network/ai_error.dart';
import '../../core/preferences/app_preferences.dart';
import '../../core/theme/app_theme.dart';
import '../../routes/app_routes.dart';
import '../../services/auth_service.dart';
import '../../services/social_auth_service.dart';
import '../../widgets/shimmer_loader.dart';

class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  final AuthService _authService = AuthService();
  final _formKey = GlobalKey<FormState>();

  bool _isLoading = true;
  bool _isSaving = false;
  bool _isDeleting = false;

  /// Sign-in provider of a social-only account (`google` / `apple`), or
  /// null for an email/password account. Comes from GET /api/auth/me.
  String? _authProvider;
  bool _showPasswordFields = false;

  String? _errorMessage;
  String? _successMessage;

  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _emailController = TextEditingController();
  final TextEditingController _currentPasswordController =
      TextEditingController();
  final TextEditingController _newPasswordController =
      TextEditingController();
  final TextEditingController _confirmPasswordController =
      TextEditingController();

  bool _loadStarted = false;

  /// Loads the profile when its tab is first opened: the shell mounts every
  /// tab at launch. On a device with no saved preferences it loads at once,
  /// because loading applies the account's language and currency.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_loadStarted) return;
    if (Visibility.of(context) || !AppPreferences.instance.loadedFromStorage) {
      _loadStarted = true;
      _loadProfile();
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _emailController.dispose();
    _currentPasswordController.dispose();
    _newPasswordController.dispose();
    _confirmPasswordController.dispose();
    super.dispose();
  }

  Future<void> _loadProfile() async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final response = await _authService.getCurrentUser();
      final user = response['user'] as Map<String, dynamic>;

      if (!mounted) return;

      _nameController.text = (user['name'] ?? '').toString();
      _emailController.text = (user['email'] ?? '').toString();
      final provider = user['authProvider']?.toString().trim();
      _authProvider =
          (provider == null || provider.isEmpty) ? null : provider;

      if (!AppPreferences.instance.loadedFromStorage) {
        final language =
            (user['preferredLanguage'] ?? 'en').toString().trim();
        final currency =
            (user['preferredCurrency'] ?? 'USD').toString().trim();

        await AppPreferences.instance.setLanguage(language);
        await AppPreferences.instance.setCurrency(currency);
      }

      setState(() {
        _isLoading = false;
      });
    } catch (error) {
      if (!mounted) return;

      setState(() {
        _isLoading = false;
        _errorMessage =
            error.toString().replaceFirst('Exception: ', '').trim();
      });
    }
  }

  /// True when the profile could not load because the user is not signed in
  /// (no token / expired session) rather than a network/server problem.
  bool get _isAuthError {
    final message = _errorMessage?.toLowerCase() ?? '';

    return message.contains('not authenticated') ||
        message.contains('not logged in') ||
        message.contains('session') ||
        message.contains('log in');
  }

  Future<void> _saveProfile() async {
    if (!_formKey.currentState!.validate()) {
      return;
    }

    setState(() {
      _isSaving = true;
      _errorMessage = null;
      _successMessage = null;
    });

    try {
      final name = _nameController.text.trim();
      final email = _emailController.text.trim();
      final newPassword = _newPasswordController.text.trim();
      final currentPassword = _currentPasswordController.text;

      final response = await _authService.updateCurrentUser(
        name: name,
        email: email,
        password: newPassword.isEmpty ? null : newPassword,
        currentPassword:
            currentPassword.isEmpty ? null : currentPassword,
        preferredLanguage: AppPreferences.instance.language,
        preferredCurrency: AppPreferences.instance.currency,
      );

      final user = response['user'] as Map<String, dynamic>;

      if (!mounted) return;

      _nameController.text = (user['name'] ?? '').toString();
      _emailController.text = (user['email'] ?? '').toString();

      _savedPreferences = (
        language: (user['preferredLanguage'] ?? 'en').toString().trim(),
        currency: (user['preferredCurrency'] ?? 'USD').toString().trim(),
      );

      await AppPreferences.instance.setLanguage(
        (user['preferredLanguage'] ?? 'en').toString().trim(),
      );

      await AppPreferences.instance.setCurrency(
        (user['preferredCurrency'] ?? 'USD').toString().trim(),
      );

      _currentPasswordController.clear();
      _newPasswordController.clear();
      _confirmPasswordController.clear();

      _showPasswordFields = false;

      setState(() {
        _isSaving = false;
        _successMessage = context.tr('profile.updatedSuccess');
      });

      HapticFeedback.mediumImpact();
    } catch (error) {
      if (!mounted) return;

      setState(() {
        _isSaving = false;
        _errorMessage =
            error.toString().replaceFirst('Exception: ', '').trim();
      });
    }
  }

  /// Language and currency the account is known to have. Restored when a
  /// newer choice cannot be saved.
  ({String language, String currency})? _savedPreferences;
  bool _syncingPreferences = false;
  bool _preferencesChangedAgain = false;

  /// Applies a language or currency at once and saves it in the background.
  ///
  /// One request runs at a time; choices made meanwhile are sent together
  /// afterwards, so the last one always wins. If saving fails, the screen
  /// goes back to the last saved choice and shows why.
  Future<void> _changePreferences({String? language, String? currency}) async {
    final prefs = AppPreferences.instance;
    _savedPreferences ??=
        (language: prefs.language, currency: prefs.currency);

    if (language != null) unawaited(prefs.setLanguage(language));
    if (currency != null) unawaited(prefs.setCurrency(currency));

    _preferencesChangedAgain = true;
    if (_syncingPreferences) return;
    _syncingPreferences = true;

    Object? failure;
    // Stops once this screen is gone: after a logout the next request would
    // be sent for whoever signs in next.
    while (_preferencesChangedAgain && mounted) {
      _preferencesChangedAgain = false;
      failure = null;
      final sent = (language: prefs.language, currency: prefs.currency);
      try {
        await _authService.updateCurrentUser(
          preferredLanguage: sent.language,
          preferredCurrency: sent.currency,
        );
        _savedPreferences = sent;
      } catch (error) {
        failure = error;
      }
    }
    _syncingPreferences = false;

    if (!mounted) return;

    if (failure != null) {
      final saved = _savedPreferences!;
      // Not awaited, so a new choice cannot slip in between the two.
      unawaited(prefs.setLanguage(saved.language));
      unawaited(prefs.setCurrency(saved.currency));
    }

    setState(() {
      _successMessage =
          failure == null ? context.tr('profile.prefSynced') : null;
      _errorMessage = failure == null
          ? null
          : isNetworkFailure(failure)
              ? context.aiErrorMessage(failure)
              : failure.toString().replaceFirst('Exception: ', '').trim();
    });
  }

  Future<void> _logout() async {
    await SocialAuthService.instance.signOutGoogle();
    await _authService.logout();

    LoginGate.clear();

    if (!mounted) return;

    // Guests land back on Home, never on a login wall.
    Navigator.of(context).pushNamedAndRemoveUntil(
      AppRoutes.home,
      (route) => false,
    );
  }

  /// Account deletion: (1) consequences + identity confirmation,
  /// (2) final "delete permanently" confirmation, (3) server-side delete.
  ///
  /// The backend re-authenticates: password for email accounts, a fresh
  /// provider sign-in for Google/Apple-only accounts. The dialogs are only
  /// a UX layer on top of that check.
  Future<void> _confirmDeleteAccount() async {
    final colors = context.triporaColors;
    final isSocial = _authProvider == 'google' || _authProvider == 'apple';
    final passwordController = TextEditingController();
    final dialogFormKey = GlobalKey<FormState>();

    final proceed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          scrollable: true,
          backgroundColor: colors.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          title: Text(
            context.tr('profile.deleteAccountQuestion'),
            style: TextStyle(
              fontFamily: 'Noto Serif',
              fontWeight: FontWeight.w600,
              color: colors.textPrimary,
            ),
          ),
          content: Form(
            key: dialogFormKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  context.tr('delete.consequences'),
                  style: TextStyle(
                    fontFamily: 'Manrope',
                    height: 1.5,
                    color: colors.textSecondary,
                  ),
                ),
                const SizedBox(height: 16),
                if (isSocial)
                  Text(
                    context.tr('delete.socialUnavailable'),
                    style: TextStyle(
                      fontFamily: 'Manrope',
                      color: colors.textSecondary,
                    ),
                  )
                else
                  TextFormField(
                    key: const Key('deleteAccountPassword'),
                    controller: passwordController,
                    obscureText: true,
                    autofillHints: const [AutofillHints.password],
                    decoration: InputDecoration(
                      labelText: context.tr('delete.passwordLabel'),
                      prefixIcon: const Icon(Icons.lock_outline),
                    ),
                    validator: (value) => (value == null || value.isEmpty)
                        ? context.tr('delete.passwordRequired')
                        : null,
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(context.tr('common.cancel')),
            ),
            FilledButton(
              key: const Key('deleteAccountContinue'),
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(context).colorScheme.error,
                foregroundColor: Theme.of(context).colorScheme.onError,
              ),
              onPressed: () {
                if (isSocial || dialogFormKey.currentState!.validate()) {
                  Navigator.pop(dialogContext, true);
                }
              },
              child: Text(
                isSocial
                    ? context.tr('delete.googleReauth')
                    : context.tr('delete.continue'),
              ),
            ),
          ],
        );
      },
    );

    final password = passwordController.text;
    passwordController.dispose();

    if (proceed != true || !mounted) return;

    // Fresh provider sign-in for social-only accounts (before the final
    // confirmation, so a cancelled sheet aborts cleanly).
    String? idToken;
    String? nonce;
    if (isSocial) {
      try {
        final result = _authProvider == 'apple'
            ? await SocialAuthService.instance.signInWithApple()
            : await SocialAuthService.instance.signInWithGoogle();
        idToken = result.idToken;
        nonce = result.nonce;
      } on SocialSignInCancelled {
        return;
      } catch (error) {
        if (!mounted) return;
        setState(() {
          _errorMessage =
              error.toString().replaceFirst('Exception: ', '').trim();
        });
        return;
      }
      if (!mounted) return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          scrollable: true,
          backgroundColor: colors.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          title: Text(
            context.tr('delete.finalTitle'),
            style: TextStyle(
              fontFamily: 'Noto Serif',
              fontWeight: FontWeight.w600,
              color: colors.textPrimary,
            ),
          ),
          content: Text(
            context.tr('delete.finalBody'),
            style: TextStyle(
              fontFamily: 'Manrope',
              height: 1.5,
              color: colors.textSecondary,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(context.tr('common.cancel')),
            ),
            FilledButton(
              key: const Key('deleteAccountConfirm'),
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(context).colorScheme.error,
                foregroundColor: Theme.of(context).colorScheme.onError,
              ),
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(context.tr('common.delete')),
            ),
          ],
        );
      },
    );

    if (confirmed != true || !mounted) return;

    setState(() {
      _isDeleting = true;
      _errorMessage = null;
      _successMessage = null;
    });

    try {
      await _authService.deleteAccount(
        currentPassword: isSocial ? null : password,
        idToken: idToken,
        nonce: nonce,
      );

      if (isSocial) {
        await SocialAuthService.instance.signOutGoogle();
      }

      LoginGate.clear();

      if (!mounted) return;

      // Account removed: return to Home as a guest, not to a login wall.
      Navigator.of(context).pushNamedAndRemoveUntil(
        AppRoutes.home,
        (route) => false,
      );
    } catch (error) {
      if (!mounted) return;

      setState(() {
        _isDeleting = false;
        _errorMessage =
            error.toString().replaceFirst('Exception: ', '').trim();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: AppPreferences.instance,
      builder: (context, _) {
        final scheme = Theme.of(context).colorScheme;

        return Scaffold(
          backgroundColor: Colors.transparent,
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            elevation: 0,
            scrolledUnderElevation: 0,
            titleSpacing: 20,
            title: Text(
              context.tr('profile.myAccount'),
              style: TextStyle(
                fontFamily: 'Noto Serif',
                fontSize: 22,
                fontWeight: FontWeight.w600,
                color: context.headingColor,
              ),
            ),
            actions: [
              // Nothing to sign out of for a guest.
              if (!_isAuthError) ...[
                IconButton(
                  onPressed: _logout,
                  tooltip: context.tr('profile.logout'),
                  icon: Icon(
                    Icons.logout_outlined,
                    color: scheme.primary,
                  ),
                ),
                const SizedBox(width: 8),
              ],
            ],
          ),
          body: _isLoading
              ? const ProfileScreenShimmer()
              : _isAuthError
                  ? _buildGuestState()
                  : LayoutBuilder(
                  builder: (context, constraints) {
                    final layout = TriporaBreakpoints.sizeFor(
                      constraints.maxWidth,
                    );
                    final isDesktop =
                        layout == TriporaLayoutSize.expanded;

                    final horizontalPadding = isDesktop
                        ? 40.0
                        : layout == TriporaLayoutSize.medium
                            ? 24.0
                            : 16.0;

                    return SingleChildScrollView(
                      padding: EdgeInsets.fromLTRB(
                        horizontalPadding,
                        12,
                        horizontalPadding,
                        48 + GlassNavMetrics.bottomClearance(context),
                      ),
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            maxWidth: 920,
                          ),
                          child: Form(
                            key: _formKey,
                            child: Column(
                              crossAxisAlignment:
                                  CrossAxisAlignment.start,
                              children: [
                                _buildProfileHeader(),

                                const SizedBox(height: 24),

                                if (_errorMessage != null) ...[
                                  _buildMessageBanner(
                                    message: _errorMessage!,
                                    isError: true,
                                  ),
                                  const SizedBox(height: 20),
                                ],

                                if (_successMessage != null) ...[
                                  _buildMessageBanner(
                                    message: _successMessage!,
                                    isError: false,
                                  ),
                                  const SizedBox(height: 20),
                                ],

                                _buildSectionLabel(
                                  eyebrow: context.tr(
                                    'profile.accountEyebrow',
                                  ),
                                  title: context.tr(
                                    'profile.personalDetails',
                                  ),
                                ),

                                const SizedBox(height: 14),

                                _buildField(
                                  controller: _nameController,
                                  label: context.tr('profile.fullName'),
                                  hint: context.tr(
                                    'profile.fullNameHint',
                                  ),
                                  icon: Icons.person_outline,
                                  textInputAction:
                                      TextInputAction.next,
                                  validator: (value) {
                                    if ((value ?? '').trim().isEmpty) {
                                      return context.tr(
                                        'profile.nameRequired',
                                      );
                                    }

                                    return null;
                                  },
                                ),

                                const SizedBox(height: 14),

                                _buildField(
                                  controller: _emailController,
                                  label: context.tr(
                                    'profile.emailAddress',
                                  ),
                                  hint: context.tr(
                                    'profile.emailHint',
                                  ),
                                  icon: Icons.email_outlined,
                                  keyboardType:
                                      TextInputType.emailAddress,
                                  textInputAction:
                                      TextInputAction.next,
                                  validator: (value) {
                                    final email =
                                        (value ?? '').trim();

                                    if (email.isEmpty) {
                                      return context.tr(
                                        'profile.emailRequired',
                                      );
                                    }

                                    if (!email.contains('@')) {
                                      return context.tr(
                                        'profile.emailInvalid',
                                      );
                                    }

                                    return null;
                                  },
                                ),

                                const SizedBox(height: 32),

                                _buildSectionLabel(
                                  eyebrow: context.tr(
                                    'profile.travelSettingsEyebrow',
                                  ),
                                  title: context.tr(
                                    'profile.preferences',
                                  ),
                                ),

                                const SizedBox(height: 14),

                                _buildAppearanceToggle(),

                                const SizedBox(height: 14),

                                _buildDropdown<String>(
                                  value: AppPreferences.instance.language,
                                  label: context.tr(
                                    'profile.preferredLanguage',
                                  ),
                                  icon: Icons.language_outlined,
                                  items: [
                                    DropdownMenuItem(
                                      value: 'en',
                                      child: Text(
                                        context.tr(
                                          'languages.english',
                                        ),
                                      ),
                                    ),
                                    DropdownMenuItem(
                                      value: 'es',
                                      child: Text(
                                        context.tr(
                                          'languages.spanish',
                                        ),
                                      ),
                                    ),
                                    DropdownMenuItem(
                                      value: 'fr',
                                      child: Text(
                                        context.tr(
                                          'languages.french',
                                        ),
                                      ),
                                    ),
                                    DropdownMenuItem(
                                      value: 'de',
                                      child: Text(
                                        context.tr(
                                          'languages.german',
                                        ),
                                      ),
                                    ),
                                    DropdownMenuItem(
                                      value: 'it',
                                      child: Text(
                                        context.tr(
                                          'languages.italian',
                                        ),
                                      ),
                                    ),
                                    DropdownMenuItem(
                                      value: 'pt',
                                      child: Text(
                                        context.tr(
                                          'languages.portuguese',
                                        ),
                                      ),
                                    ),
                                  ],
                                  onChanged: (value) {
                                    if (value != null) {
                                      _changePreferences(language: value);
                                    }
                                  },
                                ),

                                const SizedBox(height: 14),

                                _buildDropdown<String>(
                                  value: AppPreferences.instance.currency,
                                  label: context.tr(
                                    'profile.preferredCurrency',
                                  ),
                                  icon: Icons.payments_outlined,
                                  items: [
                                    DropdownMenuItem(
                                      value: 'USD',
                                      child: Text(
                                        context.tr(
                                          'currencies.usd',
                                        ),
                                      ),
                                    ),
                                    DropdownMenuItem(
                                      value: 'EUR',
                                      child: Text(
                                        context.tr(
                                          'currencies.eur',
                                        ),
                                      ),
                                    ),
                                    DropdownMenuItem(
                                      value: 'GBP',
                                      child: Text(
                                        context.tr(
                                          'currencies.gbp',
                                        ),
                                      ),
                                    ),
                                    DropdownMenuItem(
                                      value: 'CAD',
                                      child: Text(
                                        context.tr(
                                          'currencies.cad',
                                        ),
                                      ),
                                    ),
                                    DropdownMenuItem(
                                      value: 'AUD',
                                      child: Text(
                                        context.tr(
                                          'currencies.aud',
                                        ),
                                      ),
                                    ),
                                    DropdownMenuItem(
                                      value: 'AED',
                                      child: Text(
                                        context.tr(
                                          'currencies.aed',
                                        ),
                                      ),
                                    ),
                                    DropdownMenuItem(
                                      value: 'JPY',
                                      child: Text(
                                        context.tr(
                                          'currencies.jpy',
                                        ),
                                      ),
                                    ),
                                    DropdownMenuItem(
                                      value: 'CHF',
                                      child: Text(
                                        context.tr(
                                          'currencies.chf',
                                        ),
                                      ),
                                    ),
                                    DropdownMenuItem(
                                      value: 'INR',
                                      child: Text(
                                        context.tr(
                                          'currencies.inr',
                                        ),
                                      ),
                                    ),
                                    DropdownMenuItem(
                                      value: 'CFA',
                                      child: Text(
                                        context.tr(
                                          'currencies.cfa',
                                        ),
                                      ),
                                    ),
                                  ],
                                  onChanged: (value) {
                                    if (value != null) {
                                      _changePreferences(currency: value);
                                    }
                                  },
                                ),

                                const SizedBox(height: 32),

                                _buildSectionLabel(
                                  eyebrow: context.tr(
                                    'profile.accountSecurity',
                                  ),
                                  title: context.tr(
                                    'profile.password',
                                  ),
                                ),

                                const SizedBox(height: 14),

                                _buildPasswordToggle(),

                                if (_showPasswordFields) ...[
                                  const SizedBox(height: 16),

                                  _buildField(
                                    controller:
                                        _currentPasswordController,
                                    label: context.tr(
                                      'profile.currentPassword',
                                    ),
                                    hint: context.tr(
                                      'profile.currentPasswordHint',
                                    ),
                                    icon: Icons.lock_outline,
                                    obscureText: true,
                                  ),

                                  const SizedBox(height: 14),

                                  _buildField(
                                    controller:
                                        _newPasswordController,
                                    label: context.tr(
                                      'profile.newPassword',
                                    ),
                                    hint: context.tr(
                                      'profile.newPasswordHint',
                                    ),
                                    icon: Icons.lock_reset_outlined,
                                    obscureText: true,
                                    validator: (value) {
                                      if (_showPasswordFields &&
                                          (value ?? '')
                                              .trim()
                                              .isNotEmpty &&
                                          (value ?? '')
                                              .trim()
                                              .length <
                                              8) {
                                        return context.tr(
                                          'profile.passwordTooShort',
                                        );
                                      }

                                      return null;
                                    },
                                  ),

                                  const SizedBox(height: 14),

                                  _buildField(
                                    controller:
                                        _confirmPasswordController,
                                    label: context.tr(
                                      'profile.confirmPassword',
                                    ),
                                    hint: context.tr(
                                      'profile.confirmPasswordHint',
                                    ),
                                    icon:
                                        Icons.verified_user_outlined,
                                    obscureText: true,
                                    validator: (value) {
                                      if (_showPasswordFields &&
                                          _newPasswordController.text
                                              .trim()
                                              .isNotEmpty &&
                                          (value ?? '').trim() !=
                                              _newPasswordController
                                                  .text
                                                  .trim()) {
                                        return context.tr(
                                          'profile.passwordMismatch',
                                        );
                                      }

                                      return null;
                                    },
                                  ),
                                ],

                                const SizedBox(height: 28),

                                _buildSaveButton(),

                                const SizedBox(height: 36),

                                _buildDangerZone(),

                                const SizedBox(height: 16),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
        );
      },
    );
  }

  /// Shown to guests instead of the (empty) profile form: a clear sign-in
  /// prompt that returns them to this tab after they sign in.
  Widget _buildGuestState() {
    final scheme = Theme.of(context).colorScheme;

    return Center(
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
                  child: Icon(
                    Icons.person_outline,
                    size: 30,
                    color: scheme.primary,
                  ),
                ),

                const SizedBox(height: 20),

                Text(
                  context.tr('profile.signInRequired'),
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
                    onPressed: () {
                      LoginGate.openTab(
                        context,
                        tabIndex: LoginGate.profileTab,
                      );
                    },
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
    );
  }

  Widget _buildProfileHeader() {
    final colors = context.triporaColors;
    final scheme = Theme.of(context).colorScheme;

    final displayName = _nameController.text.trim().isEmpty
        ? context.tr('profile.yourProfile')
        : _nameController.text.trim();

    final email = _emailController.text.trim();

    return GlassSurface(
      variant: GlassVariant.card,
      width: double.infinity,
      borderRadius: BorderRadius.circular(GlassRadius.lg),
      padding: const EdgeInsets.all(24),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxWidth < 460;

          final identity = Row(
            children: [
              Container(
                width: 68,
                height: 68,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: context.brandFill,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Icons.person_outline,
                  size: 32,
                  color: context.onBrandFill,
                ),
              ),

              const SizedBox(width: 18),

              Expanded(
                child: Column(
                  crossAxisAlignment:
                      CrossAxisAlignment.start,
                  children: [
                    Text(
                      context.tr('profile.travelerProfile'),
                      style: TextStyle(
                        fontFamily: 'Manrope',
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1.4,
                        color: context.appStatus.info,
                      ),
                    ),

                    const SizedBox(height: 6),

                    Text(
                      displayName,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: 'Noto Serif',
                        fontSize: 24,
                        height: 1.15,
                        fontWeight: FontWeight.w600,
                        color: context.headingColor,
                      ),
                    ),

                    if (email.isNotEmpty) ...[
                      const SizedBox(height: 5),
                      Text(
                        email,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: 'Manrope',
                          fontSize: 13,
                          color: colors.textMuted,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          );

          if (compact) {
            return identity;
          }

          return Row(
            children: [
              Expanded(child: identity),

              const SizedBox(width: 24),

              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: colors.surfaceSecondary,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.public_outlined,
                      size: 16,
                      color: scheme.primary,
                    ),
                    const SizedBox(width: 7),
                    Text(
                      context.tr('profile.triporaTraveler'),
                      style: TextStyle(
                        fontFamily: 'Manrope',
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: scheme.primary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildMessageBanner({
    required String message,
    required bool isError,
  }) {
    final color = isError
        ? context.appStatus.error
        : context.appStatus.success;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: color.withValues(alpha: 0.22),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            isError
                ? Icons.error_outline
                : Icons.check_circle_outline,
            size: 20,
            color: color,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                fontFamily: 'Manrope',
                fontSize: 13,
                height: 1.45,
                color: color,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionLabel({
    required String eyebrow,
    required String title,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          eyebrow,
          style: TextStyle(
            fontFamily: 'Manrope',
            fontSize: 10,
            fontWeight: FontWeight.w700,
            letterSpacing: 1.5,
            color: context.appStatus.info,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          title,
          style: TextStyle(
            fontFamily: 'Noto Serif',
            fontSize: 22,
            fontWeight: FontWeight.w600,
            color: context.headingColor,
          ),
        ),
      ],
    );
  }

  Widget _buildField({
    required TextEditingController controller,
    required String label,
    required String hint,
    required IconData icon,
    TextInputType? keyboardType,
    TextInputAction? textInputAction,
    bool obscureText = false,
    String? Function(String?)? validator,
  }) {
    final colors = context.triporaColors;
    final scheme = Theme.of(context).colorScheme;

    return TextFormField(
      controller: controller,
      keyboardType: keyboardType,
      textInputAction: textInputAction,
      obscureText: obscureText,
      validator: validator,
      style: TextStyle(
        fontFamily: 'Manrope',
        fontSize: 14,
        color: colors.textPrimary,
      ),
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        prefixIcon: Icon(
          icon,
          color: colors.textMuted,
          size: 21,
        ),
        filled: true,
        fillColor: colors.surface.withValues(alpha: 0.35),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 15,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: context.inputBorder),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: context.inputBorder),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(
            color: scheme.primary,
            width: 1.3,
          ),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(
            color: context.appStatus.error,
          ),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(
            color: context.appStatus.error,
            width: 1.3,
          ),
        ),
      ),
    );
  }

  Widget _buildDropdown<T>({
    required T value,
    required String label,
    required IconData icon,
    required List<DropdownMenuItem<T>> items,
    required ValueChanged<T?> onChanged,
  }) {
    final colors = context.triporaColors;
    final scheme = Theme.of(context).colorScheme;

    return DropdownButtonFormField<T>(
      key: ValueKey('$label-$value'),
      initialValue: value,
      isExpanded: true,
      items: items,
      onChanged: onChanged,
      style: TextStyle(
        fontFamily: 'Manrope',
        fontSize: 14,
        color: colors.textPrimary,
      ),
      decoration: InputDecoration(
        labelText: label,
        prefixIcon: Icon(
          icon,
          color: colors.textMuted,
          size: 21,
        ),
        filled: true,
        fillColor: colors.surface.withValues(alpha: 0.35),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 15,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: context.inputBorder),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: context.inputBorder),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.all(
            Radius.circular(8),
          ),
          borderSide: BorderSide(
            color: scheme.primary,
            width: 1.3,
          ),
        ),
      ),
      dropdownColor: colors.surface,
    );
  }

  Widget _buildAppearanceToggle() {
    final colors = context.triporaColors;
    final scheme = Theme.of(context).colorScheme;
    final fullWidth = MediaQuery.sizeOf(context).width < 600;

    return GlassSurface(
      variant: GlassVariant.card,
      borderRadius: BorderRadius.circular(GlassRadius.sm),
      padding: const EdgeInsets.symmetric(
        horizontal: 16,
        vertical: 13,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: colors.surfaceSecondary,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  Icons.dark_mode_outlined,
                  size: 20,
                  color: scheme.primary,
                ),
              ),

              const SizedBox(width: 12),

              Expanded(
                child: Column(
                  crossAxisAlignment:
                      CrossAxisAlignment.start,
                  children: [
                    Text(
                      context.tr('profile.appearance'),
                      style: TextStyle(
                        fontFamily: 'Manrope',
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: colors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      context.tr('profile.appearanceDescription'),
                      style: TextStyle(
                        fontFamily: 'Manrope',
                        fontSize: 12,
                        color: colors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),

          const SizedBox(height: 14),

          // Phones (< 600 px): full width with three equal options. It
          // used to be scaled down to fit (27 px tall at 320 px). Wider
          // layouts keep the compact selector, scaled down only if a long
          // translation needs it.
          if (fullWidth)
            _appearanceSelector(fullWidth: true)
          else
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: _appearanceSelector(fullWidth: false),
            ),
        ],
      ),
    );
  }

  Widget _appearanceSelector({required bool fullWidth}) {
    // Below ~380 px the icons left too little room and "System" broke
    // mid-word; the labels alone fit (same rule as the Flights toggle).
    final icons = MediaQuery.sizeOf(context).width >= 380;

    return SegmentedButton<ThemeMode>(
      key: ValueKey('appearance-${AppPreferences.instance.themeMode}'),
      segments: [
        ButtonSegment(
          value: ThemeMode.light,
          icon: icons ? const Icon(Icons.light_mode_outlined) : null,
          label: Text(context.tr('profile.light')),
        ),
        ButtonSegment(
          value: ThemeMode.system,
          icon: icons ? const Icon(Icons.brightness_auto_outlined) : null,
          label: Text(context.tr('profile.system')),
        ),
        ButtonSegment(
          value: ThemeMode.dark,
          icon: icons ? const Icon(Icons.dark_mode_outlined) : null,
          label: Text(context.tr('profile.dark')),
        ),
      ],
      selected: {AppPreferences.instance.themeMode},
      showSelectedIcon: false,
      expandedInsets: fullWidth ? EdgeInsets.zero : null,
      style: ButtonStyle(
        // Standard density + padded: every option has a >= 48 px tap area
        // (compact density left it at 40 px on tablet and desktop).
        tapTargetSize: MaterialTapTargetSize.padded,
        visualDensity: VisualDensity.standard,
        textStyle: WidgetStateProperty.all(
          const TextStyle(
            fontFamily: 'Manrope',
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      onSelectionChanged: (selection) {
        AppPreferences.instance.setThemeMode(selection.first);
      },
    );
  }

  Widget _buildPasswordToggle() {
    final colors = context.triporaColors;
    final scheme = Theme.of(context).colorScheme;

    return GlassSurface(
      variant: GlassVariant.card,
      borderRadius: BorderRadius.circular(GlassRadius.sm),
      padding: const EdgeInsets.symmetric(
        horizontal: 16,
        vertical: 13,
      ),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: colors.surfaceSecondary,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              Icons.lock_outline,
              size: 20,
              color: scheme.primary,
            ),
          ),

          const SizedBox(width: 12),

          Expanded(
            child: Column(
              crossAxisAlignment:
                  CrossAxisAlignment.start,
              children: [
                Text(
                  context.tr('profile.changePassword'),
                  style: TextStyle(
                    fontFamily: 'Manrope',
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: colors.textPrimary,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  context.tr('profile.changePasswordDescription'),
                  style: TextStyle(
                    fontFamily: 'Manrope',
                    fontSize: 12,
                    color: colors.textMuted,
                  ),
                ),
              ],
            ),
          ),

          Switch.adaptive(
            value: _showPasswordFields,
            activeTrackColor: scheme.primary,
            onChanged: (value) {
              setState(() {
                _showPasswordFields = value;

                if (!value) {
                  _currentPasswordController.clear();
                  _newPasswordController.clear();
                  _confirmPasswordController.clear();
                }
              });
            },
          ),
        ],
      ),
    );
  }

  Widget _buildSaveButton() {
    return SizedBox(
      width: double.infinity,
      height: 50,
      child: FilledButton.icon(
        onPressed: _isSaving ? null : _saveProfile,
        style: FilledButton.styleFrom(
          backgroundColor: context.brandFill,
          foregroundColor: context.onBrandFill,
          disabledBackgroundColor: context.brandFill.withValues(
            alpha: 0.55,
          ),
          disabledForegroundColor: context.onBrandFill.withValues(
            alpha: 0.7,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(8),
          ),
          elevation: 0,
        ),
        icon: _isSaving
            ? SizedBox(
                width: 17,
                height: 17,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: context.onBrandFill,
                ),
              )
            : Icon(
                Icons.check_rounded,
                size: 19,
                color: context.onBrandFill,
              ),
        label: Text(
          _isSaving
              ? context.tr('profile.saving')
              : context.tr('profile.saveChanges'),
          style: const TextStyle(
            fontFamily: 'Manrope',
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }

  Widget _buildDangerZone() {
    final colors = context.triporaColors;
    final errorColor = Theme.of(context).colorScheme.error;

    return GlassSurface(
      variant: GlassVariant.card,
      width: double.infinity,
      borderRadius: BorderRadius.circular(GlassRadius.md),
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.warning_amber_outlined,
                size: 19,
                color: errorColor,
              ),
              const SizedBox(width: 8),
              Text(
                context.tr('profile.dangerZone'),
                style: TextStyle(
                  fontFamily: 'Manrope',
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.4,
                  color: colors.textSecondary,
                ),
              ),
            ],
          ),

          const SizedBox(height: 8),

          Text(
            context.tr('profile.deleteAccount'),
            style: TextStyle(
              fontFamily: 'Noto Serif',
              fontSize: 18,
              fontWeight: FontWeight.w600,
              color: context.headingColor,
            ),
          ),

          const SizedBox(height: 4),

          Text(
            context.tr('profile.deleteAccountDescription'),
            style: TextStyle(
              fontFamily: 'Manrope',
              fontSize: 12,
              height: 1.45,
              color: colors.textMuted,
            ),
          ),

          const SizedBox(height: 14),

          TextButton.icon(
            onPressed:
                _isDeleting ? null : _confirmDeleteAccount,
            style: TextButton.styleFrom(
              foregroundColor: errorColor,
              padding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 10,
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            icon: _isDeleting
                ? SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: errorColor,
                    ),
                  )
                : const Icon(
                    Icons.delete_outline,
                    size: 19,
                  ),
            label: Text(
              _isDeleting
                  ? context.tr('profile.deleting')
                  : context.tr('profile.deleteMyAccount'),
              style: const TextStyle(
                fontFamily: 'Manrope',
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}