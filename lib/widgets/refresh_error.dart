import 'package:material_ui/material_ui.dart';

import '../services/network_errors.dart';

/// Says in a snack bar that a list couldn't be refreshed because of [error],
/// and so still shows what it did before.
void showRefreshError(BuildContext context, Object error) {
  final message = NetworkErrorHelper.getErrorMessage(error);
  ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text('Refresh failed: $message')));
}
