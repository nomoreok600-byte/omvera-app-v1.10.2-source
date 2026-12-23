import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../api.dart';
import '../fx.dart';
import '../offline_banner.dart';
import '../store.dart';
import '../theme.dart';

/// Forgot-password flow (no email service exists on the server).
///
/// Step 1 — enter your email or username and tap "Send reset request".
/// The server creates a short single-use reset code (8 chars, 24h) and
/// ALWAYS answers the same generic success, whether or not the account
/// exists. The code itself is never sent to the app: a logged-in admin
/// reads pending codes (GET /api/auth/reset-requests) and hands the code
/// to the user out of band (chat, in person, ...).
///
/// Step 2 — enter the code from the admin plus a new password. On success
/// the user goes back to sign in with the new password.
///
/// Reached from the "Forgot password?" link on AuthForm (lib/widgets.dart).
/// Shown as a full-screen route pushed above the sign-in bottom sheet, so
/// "Back to sign in" pops straight back to the sheet.
class ForgotPasswordScreen extends StatefulWidget {
  const ForgotPasswordScreen({super.key});

  @override
  State<ForgotPasswordScreen> createState() => _ForgotPasswordScreenState();
}

class _ForgotPasswordScreenState extends State<ForgotPasswordScreen> {
  // 0 = enter identifier, 1 = enter code + new password, 2 = done.
  int _step = 0;
  final _id = TextEditingController();
  final _code = TextEditingController();
  final _pass = TextEditingController();
  final _confirm = TextEditingController();
  bool _busy = false;
  String? _error;
  String? _info;

  @override
  void dispose() {
    _id.dispose();
    _code.dispose();
    _pass.dispose();
    _confirm.dispose();
    super.dispose();
  }

  InputDecoration _glassDecoration(String label) {
    return InputDecoration(
      labelText: label,
      filled: true,
      fillColor: Colors.white.withOpacity(0.06),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: const BorderSide(color: XcomixTheme.glassBorder),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: const BorderSide(color: XcomixTheme.glassBorder),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        // Mode-aware focus border (v1.7.5 audit): the theme's
        // secondary is cyan in safe mode, ember in adult mode.
        borderSide: BorderSide(
            color: XcomixTheme.modePrimary(context.read<AppStore>().adult),
            width: 1.5),
      ),
    );
  }

  Future<void> _requestCode() async {
    if (_id.text.trim().isEmpty) {
      setState(() => _error = 'Enter your email or username.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _info = null;
    });
    try {
      final api = context.read<AppStore>().api;
      final msg = await api.requestPasswordReset(_id.text.trim());
      if (!mounted) return;
      setState(() {
        _info = msg;
        _step = 1;
      });
    } on ApiException catch (e) {
      if (mounted) {
        setState(() => _error = userFacingError(e.message) ??
            'Something went wrong. Please try again.');
      }
    } catch (e) {
      if (mounted) {
        setState(() => _error =
            userFacingError(e) ?? 'Something went wrong. Please try again.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _resetPassword() async {
    final code = _code.text.trim().toUpperCase();
    if (code.isEmpty) {
      setState(() => _error = 'Enter the reset code from the admin.');
      return;
    }
    if (_pass.text.length < 6) {
      setState(() => _error = 'New password must be 6+ characters.');
      return;
    }
    if (_pass.text != _confirm.text) {
      setState(() => _error = 'New passwords do not match.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _info = null;
    });
    try {
      final api = context.read<AppStore>().api;
      final msg = await api.resetPassword(code, _pass.text);
      if (!mounted) return;
      setState(() {
        _info = msg;
        _step = 2;
      });
    } on ApiException catch (e) {
      if (mounted) {
        setState(() => _error = userFacingError(e.message) ??
            'Something went wrong. Please try again.');
      }
    } catch (e) {
      if (mounted) {
        setState(() => _error =
            userFacingError(e) ?? 'Something went wrong. Please try again.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Mode-aware accents (v1.7.5 audit): watches the store so a mode
    // switch rebuilds the screen. No explicit Scaffold background:
    // the theme's mode-aware scaffoldBackgroundColor applies.
    final adult = context.watch<AppStore>().adult;
    final accent = XcomixTheme.modePrimary(adult);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Reset password'),
        backgroundColor:
            adult ? XcomixTheme.adultBackground : XcomixTheme.background,
      ),
      // Offline banner (v1.4.1): requesting a code needs the network.
      // Retry just re-checks connectivity — the form itself is local.
      body: Column(
        children: [
          const OfflineBanner(),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: GlassPanel(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: AnimatedLogo(
                        adult: adult,
                        logoSize: 36,
                        fontSize: 20,
                      ),
                    ),
                    const SizedBox(height: 16),
                    if (_step == 0) ...[
                      const Text(
                        'We will create a reset code for your account.',
                        style: TextStyle(color: XcomixTheme.text, fontSize: 15),
                      ),
                      const SizedBox(height: 8),
                      const Text(
                        'There is no email reset — ask a site admin for your code after requesting it.',
                        style:
                            TextStyle(fontSize: 13, color: XcomixTheme.dimText),
                      ),
                      const SizedBox(height: 16),
                      TextField(
                        controller: _id,
                        keyboardType: TextInputType.emailAddress,
                        decoration: _glassDecoration('Email or username'),
                        onSubmitted: (_) => _requestCode(),
                      ),
                      const SizedBox(height: 16),
                      NeonButton(
                        label: 'Send reset request',
                        onPressed: _busy ? null : _requestCode,
                        isLoading: _busy,
                      ),
                    ] else if (_step == 1) ...[
                      if (_info != null) ...[
                        Text(
                          _info!,
                          style: const TextStyle(
                              fontSize: 13, color: XcomixTheme.dimText),
                        ),
                        const SizedBox(height: 16),
                      ],
                      TextField(
                        controller: _code,
                        textCapitalization: TextCapitalization.characters,
                        inputFormatters: [
                          FilteringTextInputFormatter.allow(
                              RegExp(r'[A-Za-z0-9]')),
                          LengthLimitingTextInputFormatter(12),
                        ],
                        decoration: _glassDecoration('Reset code from admin'),
                        onSubmitted: (_) => _resetPassword(),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _pass,
                        obscureText: true,
                        decoration: _glassDecoration('New password'),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _confirm,
                        obscureText: true,
                        decoration: _glassDecoration('Confirm new password'),
                        onSubmitted: (_) => _resetPassword(),
                      ),
                      const SizedBox(height: 16),
                      NeonButton(
                        label: 'Reset password',
                        onPressed: _busy ? null : _resetPassword,
                        isLoading: _busy,
                      ),
                      TextButton(
                        onPressed: _busy
                            ? null
                            : () => setState(() {
                                  _step = 0;
                                  _error = null;
                                  _info = null;
                                }),
                        child: const Text('Request a new code instead'),
                      ),
                    ] else ...[
                      Icon(Icons.check_circle_outline, size: 48, color: accent),
                      const SizedBox(height: 12),
                      Text(
                        _info ?? 'Password reset. You can now sign in.',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                            color: XcomixTheme.text, fontSize: 15),
                      ),
                      const SizedBox(height: 16),
                      NeonButton(
                        label: 'Back to sign in',
                        onPressed: () => Navigator.pop(context),
                      ),
                    ],
                    if (_error != null) ...[
                      const SizedBox(height: 12),
                      Text(_error!, style: const TextStyle(color: XcomixTheme.crimson)),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
