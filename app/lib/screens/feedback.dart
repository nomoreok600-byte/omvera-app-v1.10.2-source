// In-app feedback (v1.4.0): bug reports and feature requests, for
// logged-in users and guests alike (every install has a stable
// anonymous install id — see AppStore.installId). POST /api/feedback.
// Validation is client-side (title 3–120 chars, body 10–4000 chars)
// with inline errors; success shows a clear success state and clears
// the form; failure shows a generic error via userFacingError — never
// the raw error (it may embed a URL or hostname).
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../fx.dart';
import '../offline_banner.dart';
import '../store.dart';
import '../theme.dart';

/// Pure validation, unit-testable. Returns the inline error or null.
String? validateFeedbackTitle(String title) {
  final t = title.trim();
  if (t.length < 3) return 'Please give your report a short title (at least 3 characters).';
  if (t.length > 120) return 'Title is too long — please keep it under 120 characters.';
  return null;
}

String? validateFeedbackBody(String body) {
  final t = body.trim();
  if (t.length < 10) return 'Please describe it in a little more detail (at least 10 characters).';
  if (t.length > 4000) return 'That is too long — please keep it under 4000 characters.';
  return null;
}

class FeedbackScreen extends StatefulWidget {
  const FeedbackScreen({super.key});

  @override
  State<FeedbackScreen> createState() => _FeedbackScreenState();
}

class _FeedbackScreenState extends State<FeedbackScreen> {
  String _type = 'bug';
  final _titleController = TextEditingController();
  final _bodyController = TextEditingController();
  String? _titleError;
  String? _bodyError;
  String? _submitError;
  bool _sending = false;
  bool _sent = false;

  @override
  void dispose() {
    _titleController.dispose();
    _bodyController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final titleError = validateFeedbackTitle(_titleController.text);
    final bodyError = validateFeedbackBody(_bodyController.text);
    setState(() {
      _titleError = titleError;
      _bodyError = bodyError;
      _submitError = null;
    });
    if (titleError != null || bodyError != null) return;
    setState(() => _sending = true);
    try {
      final store = context.read<AppStore>();
      await store.api.submitFeedback(
        type: _type,
        title: _titleController.text.trim(),
        body: _bodyController.text.trim(),
        installId: store.installId,
      );
      if (!mounted) return;
      setState(() {
        _sending = false;
        _sent = true;
      });
      _titleController.clear();
      _bodyController.clear();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _sending = false;
        _submitError = userFacingError(e) ??
            'Could not send your report. Please try again later.';
      });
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
        backgroundColor: Colors.transparent,
        elevation: 0,
        iconTheme: IconThemeData(color: accent),
        title: const Text('Report a bug / Request a feature',
            style: XcomixTheme.titleMedium),
      ),
      // Offline banner (v1.4.1): feedback needs the network to send.
      // Retry just re-checks connectivity — the form itself is local.
      body: Column(
        children: [
          const OfflineBanner(),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
              children: [
                if (_sent)
            GlassPanel(
              radius: 16,
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Icon(Icons.check_circle_outline,
                      color: accent, size: 28),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Text(
                      'Thanks — your report was sent.',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: XcomixTheme.text,
                        fontSize: 15,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          if (_sent) const SizedBox(height: 20),
          const Text(
            'What is this about?',
            style: TextStyle(
                fontWeight: FontWeight.w700, color: XcomixTheme.text),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              NeonPill(
                label: 'Bug',
                icon: Icons.bug_report_outlined,
                selected: _type == 'bug',
                onTap: () => setState(() => _type = 'bug'),
              ),
              const SizedBox(width: 8),
              NeonPill(
                label: 'Feature request',
                icon: Icons.lightbulb_outline,
                selected: _type == 'feature',
                onTap: () => setState(() => _type = 'feature'),
              ),
            ],
          ),
          const SizedBox(height: 20),
          TextField(
            controller: _titleController,
            maxLength: 120,
            style: const TextStyle(color: XcomixTheme.text),
            decoration: InputDecoration(
              labelText: 'Title',
              hintText: 'A short summary',
              errorText: _titleError,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            onChanged: (_) {
              if (_titleError != null) {
                setState(() => _titleError = null);
              }
            },
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _bodyController,
            maxLength: 4000,
            maxLines: 8,
            minLines: 5,
            style: const TextStyle(color: XcomixTheme.text),
            decoration: InputDecoration(
              labelText: 'Description',
              hintText: 'What happened, or what would you like to see?',
              errorText: _bodyError,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            onChanged: (_) {
              if (_bodyError != null) {
                setState(() => _bodyError = null);
              }
            },
          ),
          if (_submitError != null) ...[
            const SizedBox(height: 12),
            Text(_submitError!,
                style: const TextStyle(color: XcomixTheme.crimson)),
          ],
          const SizedBox(height: 20),
          NeonButton(
            label: _type == 'bug' ? 'Send bug report' : 'Send request',
            icon: Icons.send_outlined,
            isLoading: _sending,
            onPressed: _sending ? null : _submit,
          ),
          const SizedBox(height: 12),
          const Text(
            'Reports are sent anonymously unless you are signed in.',
            textAlign: TextAlign.center,
            style: TextStyle(color: XcomixTheme.dimText, fontSize: 12),
          ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
