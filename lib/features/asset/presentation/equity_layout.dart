import 'package:flutter/material.dart';
import '../../../core/constants/item_types.dart';

IconData itemIcon(String type) => switch (canonicalItemType(type)) {
  'balance' => Icons.account_balance_wallet_outlined,
  'times' => Icons.layers_outlined,
  'duration' => Icons.schedule,
  'ticket' => Icons.confirmation_number_outlined,
  'points' => Icons.star_border_rounded,
  'mileage' => Icons.flight,
  'service' => Icons.event_available_outlined,
  'credit' => Icons.credit_card,
  'debt' => Icons.receipt_long_outlined,
  'usage_quota' => Icons.bolt_outlined,
  _ => Icons.widgets_outlined,
};

class EquityPanel extends StatelessWidget {
  const EquityPanel(this.children, {super.key, this.padding = 16});
  final List<Widget> children;
  final double padding;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 14),
      padding: EdgeInsets.all(padding),
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border.all(color: colors.outlineVariant.withValues(alpha: .52)),
        borderRadius: BorderRadius.circular(17),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: children,
        ),
      ),
    );
  }
}

class EquityColumns extends StatelessWidget {
  const EquityColumns({
    super.key,
    required this.left,
    required this.right,
    this.leftFlex = 9,
    this.rightFlex = 5,
    this.preview = const [],
    this.compactRight,
    this.last = const [],
  });
  final List<Widget> left, right, last, preview;
  final List<Widget>? compactRight;
  final int leftFlex, rightFlex;
  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 1160),
      child: LayoutBuilder(
        builder: (context, c) {
          Widget stack(List<Widget> children) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: children,
          );
          if (c.maxWidth < 840 ||
              MediaQuery.textScalerOf(context).scale(16) > 21) {
            return stack([...left, ...(compactRight ?? right), ...last]);
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(flex: leftFlex, child: stack([...left, ...last])),
              const SizedBox(width: 18),
              Expanded(flex: rightFlex, child: stack([...preview, ...right])),
            ],
          );
        },
      ),
    ),
  );
}

/// Secondary, read-only projection of the form. It is intentionally omitted
/// when the content stacks, so mobile users only read the entered values once.
class EquitySummary extends StatelessWidget {
  const EquitySummary({
    super.key,
    required this.caption,
    required this.title,
    required this.value,
    this.note,
  });
  final String caption, title, value;
  final String? note;
  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(bottom: 14),
    padding: const EdgeInsets.all(20),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(17),
      gradient: const LinearGradient(
        colors: [Color(0xff1946c3), Color(0xff3978f6)],
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
      ),
    ),
    child: DefaultTextStyle(
      style: Theme.of(
        context,
      ).textTheme.bodyMedium!.copyWith(color: Colors.white),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(caption, maxLines: 2, overflow: TextOverflow.ellipsis),
          const SizedBox(height: 10),
          Text(
            title,
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 19),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 20),
          if (note != null)
            Text(note!, style: const TextStyle(color: Colors.white70)),
          Text(
            value,
            style: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    ),
  );
}

class EquityReview extends StatelessWidget {
  const EquityReview(this.title, this.entries, {super.key});
  final String title;
  final List<(String, String)> entries;
  @override
  Widget build(BuildContext context) => EquityPanel([
    Text(
      title,
      style: Theme.of(
        context,
      ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
    ),
    for (final entry in entries)
      Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Flexible(
              flex: 4,
              child: Text(
                entry.$1,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(flex: 6, child: Text(entry.$2, textAlign: TextAlign.end)),
          ],
        ),
      ),
  ]);
}

class ItemBadge extends StatelessWidget {
  const ItemBadge(this.type, {super.key});
  final String type;
  @override
  Widget build(BuildContext context) {
    final color = switch (type) {
      'usage_quota' => const Color(0xff8952ed),
      'balance' => const Color(0xff099777),
      _ => Theme.of(context).colorScheme.primary,
    };
    return DecoratedBox(
      decoration: BoxDecoration(
        color: color.withValues(alpha: .1),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Padding(
        padding: const EdgeInsets.all(9),
        child: Icon(itemIcon(type), color: color, size: 21),
      ),
    );
  }
}

class EquitySheet extends StatelessWidget {
  const EquitySheet({
    super.key,
    required this.title,
    required this.child,
    this.messenger,
    required this.action,
    required this.save,
  });
  final GlobalKey<ScaffoldMessengerState>? messenger;
  final String title, action;
  final Widget child;
  final VoidCallback save;
  @override
  Widget build(BuildContext context) {
    final mobile = MediaQuery.sizeOf(context).width < 800;
    final contents = ScaffoldMessenger(
      key: messenger,
      child: Scaffold(
        appBar: AppBar(
          leading: BackButton(onPressed: () => Navigator.pop(context)),
          title: Text(title),
          centerTitle: false,
        ),
        body: SafeArea(
          child: SingleChildScrollView(
            padding: EdgeInsets.all(mobile ? 12 : 22),
            child: child,
          ),
        ),
        bottomNavigationBar: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
            child: Wrap(
              alignment: WrapAlignment.end,
              spacing: 12,
              children: [
                OutlinedButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('取消'),
                ),
                FilledButton.icon(
                  key: const ValueKey('equity-submit'),
                  onPressed: save,
                  icon: const Icon(Icons.check, size: 18),
                  label: Text(action),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    return mobile
        ? Dialog.fullscreen(child: contents)
        : Dialog(
            insetPadding: const EdgeInsets.all(18),
            clipBehavior: Clip.antiAlias,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1040, maxHeight: 820),
              child: contents,
            ),
          );
  }
}

class FieldPair extends StatelessWidget {
  const FieldPair(
    this.first,
    this.second, {
    this.minPairWidth = 320,
    super.key,
  });
  final double minPairWidth;
  final Widget first, second;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (ctx, c) =>
        c.maxWidth < minPairWidth || MediaQuery.textScalerOf(ctx).scale(16) > 19
        ? Column(children: [first, const SizedBox(height: 12), second])
        : Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: first),
              const SizedBox(width: 12),
              Expanded(child: second),
            ],
          ),
  );
}
