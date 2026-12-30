import 'dart:math' as math;

import 'package:flutter/material.dart';

/// 全应用统一下拉框：菜单**从下沿向下展开**，放不下就在菜单内部滚动，
/// 不再向上翻盖住上方的字段（例如「选择商户」）。
///
/// 实现方式：包一层 `DropdownButtonFormField`，按字段在屏幕上的位置，把
/// `menuMaxHeight` 限制成「下沿到屏幕底部的可用空间」。Flutter 内部的
/// `_DropdownRoute` 只有在菜单高于下方空间时才向上翻；高度被限制住，
/// 就永远向下展开，超出的部分由菜单自身滚动。
/// 外观、水波纹、校验、无障碍语义都沿用原生实现，不自己画。
class AppDropdownFormField<T> extends StatefulWidget {
  const AppDropdownFormField({
    super.key,
    this.initialValue,
    required this.items,
    this.onChanged,
    this.decoration,
    this.style,
    this.hint,
    this.isExpanded = false,
    this.isDense = false,
    this.enabled = true,
    this.menuMaxHeight = 320,
    this.validator,
    this.onTap,
    this.focusNode,
  });

  final T? initialValue;
  final List<DropdownMenuItem<T>> items;
  final ValueChanged<T?>? onChanged;
  final InputDecoration? decoration;
  final TextStyle? style;
  final Widget? hint;
  final bool isExpanded;
  final bool isDense;
  final bool enabled;
  final double menuMaxHeight;
  final FormFieldValidator<T>? validator;
  final VoidCallback? onTap;
  final FocusNode? focusNode;

  /// 与 `DropdownButton.value` 对齐，便于外部只读检查当前值。
  T? get value => initialValue;

  @override
  State<AppDropdownFormField<T>> createState() =>
      _AppDropdownFormFieldState<T>();
}

class _AppDropdownFormFieldState<T> extends State<AppDropdownFormField<T>> {
  @override
  Widget build(BuildContext context) {
    // 上限取屏幕高度的 40%：菜单一定落在字段下方，超出的条目由菜单自身滚动。
    final screen = MediaQuery.sizeOf(context).height;
    final maxHeight = math.min(widget.menuMaxHeight, screen * 0.4);
    return DropdownButtonFormField<T>(
      initialValue: widget.initialValue,
      items: widget.items,
      onChanged: widget.enabled ? widget.onChanged : null,
      decoration:
          widget.decoration ??
          const InputDecoration(border: OutlineInputBorder()),
      style: widget.style,
      hint: widget.hint,
      isExpanded: widget.isExpanded,
      isDense: widget.isDense,
      menuMaxHeight: maxHeight,
      validator: widget.validator,
      onTap: widget.onTap,
      focusNode: widget.focusNode,
      borderRadius: BorderRadius.circular(10),
    );
  }
}
