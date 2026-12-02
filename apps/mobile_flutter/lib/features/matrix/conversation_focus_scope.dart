import 'package:flutter/widgets.dart';

/// A covered chat stays mounted. Its composer and tool fields must not
/// reconnect to the keyboard until the user edits on this route again.
class ConversationFocusScope extends StatelessWidget {
  const ConversationFocusScope({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => ExcludeFocus(
      excluding: ModalRoute.isCurrentOf(context) == false, child: child);
}
