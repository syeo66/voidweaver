import 'package:material_ui/material_ui.dart';

/// What a screen shows in place of its content when loading it failed: the
/// reason ([message]) and a Retry button. One look for every list, so they
/// don't drift apart.
class RetryMessage extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;

  const RetryMessage({super.key, required this.message, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // Scrolls when the message doesn't fit (landscape, large text)
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.error_outline,
              size: 64,
              color: theme.colorScheme.error,
              semanticLabel: 'Error',
            ),
            const SizedBox(height: 16),
            Text(
              message,
              style: theme.textTheme.bodyLarge,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            ElevatedButton(onPressed: onRetry, child: const Text('Retry')),
          ],
        ),
      ),
    );
  }
}
