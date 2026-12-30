import 'package:flutter/material.dart';

/// 新增操作与搜索共用固定的工具栏，列表滚动时不会盖住条目或行内操作。
class ListSearchBar extends StatelessWidget {
  const ListSearchBar({
    super.key,
    required this.search,
    required this.addLabel,
    required this.onAdd,
    this.filter,
  });

  final Widget search;
  final String addLabel;
  final VoidCallback onAdd;
  final Widget? filter;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 700;
        final scaled = MediaQuery.textScalerOf(context).scale(14);
        // 小屏放大文字后保留完整搜索输入区和有可访问名称的触控目标。
        final compact =
            constraints.maxWidth < 310 ||
            (constraints.maxWidth < 440 && scaled > 18);
        final style = FilledButton.styleFrom(
          minimumSize: const Size(48, 48),
          padding: EdgeInsets.symmetric(horizontal: compact ? 0 : 12),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        );
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(child: search),
                  if (wide && filter != null) ...[
                    const SizedBox(width: 12),
                    SizedBox(width: 240, child: filter),
                  ],
                  const SizedBox(width: 10),
                  if (compact)
                    Tooltip(
                      message: addLabel,
                      child: FilledButton(
                        style: style,
                        onPressed: onAdd,
                        child: const Icon(Icons.add, size: 22),
                      ),
                    )
                  else
                    FilledButton.icon(
                      onPressed: onAdd,
                      style: style,
                      icon: const Icon(Icons.add, size: 20),
                      label: Text(addLabel),
                    ),
                ],
              ),
              if (!wide && filter != null) ...[
                const SizedBox(height: 8),
                filter!,
              ],
            ],
          ),
        );
      },
    );
  }
}
