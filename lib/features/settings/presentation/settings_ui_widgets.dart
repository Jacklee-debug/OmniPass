import 'package:flutter/material.dart';

/// 同一组菜单同时用于手机和桌面。窄屏或放大文字时，状态另起一行。
class AccountEntry extends StatelessWidget {
  const AccountEntry({
    super.key,
    required this.icon,
    required this.title,
    required this.onTap,
    this.status,
    this.selected = false,
    this.compact = false,
    this.warning = false,
  });
  final String title;
  final IconData icon;
  final String? status;
  final VoidCallback onTap;
  final bool selected, compact, warning;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final large = MediaQuery.textScalerOf(context).scale(16) > 20;
    final positive = status == '已开启';
    final color = selected ? colors.primary : colors.onSurface;
    final badge = status == null
        ? null
        : Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            decoration: BoxDecoration(
              color: warning
                  ? colors.errorContainer
                  : positive
                  ? const Color(0xFF087361).withValues(alpha: .14)
                  : colors.surfaceContainerHighest.withValues(alpha: .65),
              borderRadius: BorderRadius.circular(7),
            ),
            child: Text(
              status!,
              style: TextStyle(
                fontSize: 12,
                color: warning
                    ? colors.onErrorContainer
                    : positive
                    ? (colors.brightness == Brightness.dark
                          ? const Color(0xFF80E8CF)
                          : const Color(0xFF087361))
                    : colors.onSurfaceVariant,
              ),
            ),
          );
    final label = Text(
      title,
      style: TextStyle(
        color: color,
        fontSize: compact ? 14 : 16,
        fontWeight: FontWeight.w500,
      ),
    );
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: selected
            ? colors.primary.withValues(alpha: 0.12)
            : Colors.transparent,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: compact ? 39 : 52),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 10 : 14,
                vertical: compact ? 6 : 9,
              ),
              child: Row(
                children: [
                  Icon(
                    icon,
                    size: 20,
                    color: selected ? colors.primary : colors.onSurfaceVariant,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: large && badge != null
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [label, const SizedBox(height: 5), badge],
                          )
                        : label,
                  ),
                  if (!large && badge != null) badge,
                  if (!compact)
                    Icon(
                      Icons.chevron_right,
                      color: colors.onSurfaceVariant,
                      size: 19,
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class AccountGroup extends StatelessWidget {
  const AccountGroup({super.key, required this.children, this.heading});
  final String? heading;
  final List<Widget> children;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (heading != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 5, left: 5),
            child: Text(
              heading!,
              style: TextStyle(
                color: colors.onSurfaceVariant,
                fontSize: 13,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        Material(
          color: colors.surface,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(
              color: colors.outlineVariant.withValues(alpha: .54),
            ),
          ),
          child: Column(
            children: [
              for (var i = 0; i < children.length; i++) ...[
                if (i > 0)
                  Divider(
                    height: 1,
                    indent: 42,
                    color: colors.outlineVariant.withValues(alpha: .54),
                  ),
                children[i],
              ],
            ],
          ),
        ),
      ],
    );
  }
}
