import 'package:flutter/cupertino.dart';

import '../../ui/components/wechat_list_tile.dart';
import '../../ui/foundation/wechat_tokens.dart';
import 'member_directory_service.dart';

class MemberSelectionSearch extends StatelessWidget {
  const MemberSelectionSearch(
      {super.key,
      this.fieldKey,
      this.placeholder = '搜索',
      this.controller,
      required this.onChanged});
  final Key? fieldKey;
  final String placeholder;
  final TextEditingController? controller;
  final ValueChanged<String> onChanged;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.all(12),
        child: CupertinoSearchTextField(
            key: fieldKey,
            placeholder: placeholder,
            controller: controller,
            onChanged: onChanged),
      );
}

class MemberSelectionRow extends StatelessWidget {
  const MemberSelectionRow(
      {super.key,
      required this.avatar,
      required this.title,
      this.subtitle,
      this.selected,
      this.onTap,
      this.trailing});
  final Widget avatar;
  final String title;
  final Widget? subtitle;
  final bool? selected;
  final VoidCallback? onTap;
  final Widget? trailing;
  @override
  Widget build(BuildContext context) => WeChatListTile(
        leading: avatar,
        leadingSize: WeChatDimensions.contactAvatar,
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: subtitle,
        trailing: trailing ??
            (selected == null
                ? null
                : Icon(selected!
                    ? CupertinoIcons.check_mark_circled_solid
                    : CupertinoIcons.circle)),
        onTap: onTap,
      );
}

class MemberSelectionList extends StatefulWidget {
  const MemberSelectionList(
      {super.key,
      required this.entries,
      required this.selectedIds,
      required this.avatarBuilder,
      required this.onTap,
      this.placeholder = '搜索群成员',
      this.emptyText = '未找到群成员',
      this.searchKey,
      this.header,
      this.rowKey,
      this.listKey});
  final List<MemberDirectoryEntry> entries;
  final Set<String> selectedIds;
  final Widget Function(MemberDirectoryEntry) avatarBuilder;
  final ValueChanged<MemberDirectoryEntry>? onTap;
  final String placeholder, emptyText;
  final Key? searchKey, listKey;
  final Widget? header;
  final Key Function(MemberDirectoryEntry)? rowKey;
  @override
  State<MemberSelectionList> createState() => _MemberSelectionListState();
}

class _MemberSelectionListState extends State<MemberSelectionList> {
  String query = '';
  @override
  Widget build(BuildContext context) {
    final entries = sortAndFilterMemberEntries(widget.entries, query);
    return Column(children: [
      if (widget.header != null) widget.header!,
      MemberSelectionSearch(
          fieldKey: widget.searchKey,
          placeholder: widget.placeholder,
          onChanged: (value) => setState(() => query = value)),
      Expanded(
          child: entries.isEmpty
              ? Center(child: Text(widget.emptyText))
              : ListView.builder(
                  key: widget.listKey,
                  itemCount: entries.length,
                  itemBuilder: (_, index) {
                    final entry = entries[index];
                    return MemberSelectionRow(
                        key: widget.rowKey?.call(entry),
                        avatar: widget.avatarBuilder(entry),
                        title: entry.displayName,
                        selected: widget.selectedIds.contains(entry.userId),
                        onTap: widget.onTap == null
                            ? null
                            : () => widget.onTap!(entry));
                  })),
    ]);
  }
}
