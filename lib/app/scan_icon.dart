import 'package:flutter/material.dart';

/// 「扫一扫」标准图标：四角括号 + 中间一横杠（[▬]）。
/// 纯 CustomPaint 绘制，风格与微信等主流 App 一致。
class ScanIcon extends StatelessWidget {
  const ScanIcon({super.key, this.size = 24, this.color});

  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: Size.square(size),
      painter: _ScanPainter(
        color ?? IconTheme.of(context).color ?? Colors.black,
      ),
    );
  }
}

class _ScanPainter extends CustomPainter {
  _ScanPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = size.width / 12
      ..strokeCap = StrokeCap.round;

    final s = size.width;
    final arm = s * 0.28; // 括号臂长
    final inset = s * 0.08;
    final r = Radius.circular(s * 0.06);

    // 四角括号（L 形，圆角）
    void corner(double x, double y, double dx, double dy) {
      final path = Path()
        ..moveTo(x + dx * arm, y)
        ..arcToPoint(Offset(x, y + dy * arm),
            radius: r, clockwise: dx * dy > 0);
      canvas.drawPath(path, paint);
    }

    corner(inset, inset, 1, 1);
    corner(s - inset, inset, -1, 1);
    corner(inset, s - inset, 1, -1);
    corner(s - inset, s - inset, -1, -1);

    // 中间一横杠
    canvas.drawLine(
      Offset(s * 0.24, s * 0.5),
      Offset(s * 0.76, s * 0.5),
      paint,
    );
  }

  @override
  bool shouldRepaint(_ScanPainter oldDelegate) =>
      oldDelegate.color != color;
}
