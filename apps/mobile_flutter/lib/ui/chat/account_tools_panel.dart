import 'package:flutter/cupertino.dart';

import 'chat_tools.dart';

class AccountToolsPanel extends StatefulWidget {
  const AccountToolsPanel(
      {super.key,
      required this.load,
      required this.activate,
      required this.tools,
      required this.onToolSelected});
  final Future<Set<String>> Function() load;
  final Future<String> Function(String code) activate;
  final Map<String, ChatTool> tools;
  final ValueChanged<ChatTool> onToolSelected;

  @override
  State<AccountToolsPanel> createState() => _AccountToolsPanelState();
}

class _AccountToolsPanelState extends State<AccountToolsPanel> {
  final code = TextEditingController();
  Set<String> grants = {};
  bool busy = true;
  bool loadFailed = false;
  String message = '';

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    setState(() {
      busy = true;
      loadFailed = false;
      message = '';
    });
    try {
      final result = await widget.load();
      if (mounted) setState(() => grants = result);
    } catch (_) {
      if (mounted) setState(() => loadFailed = true);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> submitCode() async {
    if (busy || code.text.trim().isEmpty) return;
    setState(() {
      busy = true;
      message = '';
    });
    try {
      final id = await widget.activate(code.text.trim());
      if (!mounted) return;
      code.clear();
      setState(() {
        grants = {...grants, id};
        message = '工具已激活';
      });
    } catch (_) {
      if (mounted) setState(() => message = '激活失败，请检查激活码或网络后重试');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  void dispose() {
    code.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
        height: 232,
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(children: [
              Expanded(
                  child: CupertinoTextField(
                      controller: code,
                      placeholder: '输入工具激活码',
                      keyboardType: TextInputType.number,
                      obscureText: true,
                      autocorrect: false,
                      enableSuggestions: false,
                      onSubmitted: (_) => submitCode())),
              CupertinoButton(
                  onPressed: busy ? null : submitCode, child: const Text('激活')),
            ]),
          ),
          if (message.isNotEmpty)
            Text(message, style: const TextStyle(fontSize: 13)),
          if (loadFailed)
            CupertinoButton(
                onPressed: busy ? null : load,
                child: const Text('加载工具失败，点此重试')),
          Expanded(
              child: ChatToolsPanel(
            tools: [
              ...ChatToolRegistry.tools,
              for (final entry in widget.tools.entries)
                if (grants.contains(entry.key)) entry.value
            ],
            onToolSelected: widget.onToolSelected,
          )),
        ]),
      );
}
