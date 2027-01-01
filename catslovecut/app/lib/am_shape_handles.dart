import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'am_ui.dart';

/// `GeometryKt.rot`: [v] turned by [deg] degrees, clockwise on screen.
Offset amRot(Offset v, double deg) {
  final a = deg * 0.01745329252, c = math.cos(a), s = math.sin(a);
  return Offset(v.dx * c - v.dy * s, v.dx * s + v.dy * c);
}

/// [p] through the renderer's `matrix` (a, b, c, d, tx, ty).
Offset amApply(List m, List p) {
  final x = (p[0] as num).toDouble(), y = (p[1] as num).toDouble();
  return Offset(
    (m[0] as num) * x + (m[2] as num) * y + (m[4] as num),
    (m[1] as num) * x + (m[3] as num) * y + (m[5] as num),
  );
}

/// One live shape handle drag (gLa.X): the handle, the touch already sent and the newest one,
/// in scene pixels. The renderer's `drag_handle` op makes each step's edits.
class AmHandleDrag {
  AmHandleDrag(this.index, this.at) : sent = at;

  final int index;
  Offset sent, at;
}

/// SETI.renderSelection in editmode_live_shape: the outline in the single selection style and
/// every handle, the [selected] one larger in the accent color; while [dragging]
/// (editmode_live_shape_handle) only the selected handle, over a halo. [k] is screen pixels per
/// scene pixel.
class AmShapeHandles extends CustomPainter {
  AmShapeHandles(this.data, this.k, {this.selected, this.dragging = false});

  final Map<String, dynamic> data;
  final double k;
  final int? selected;
  final bool dragging;

  // Measured on AM: these sizes come out in dp on screen (the code's optiRate and canvas
  // factors cancel), unlike the motion path points'.
  static const _u = 1.0;

  @override
  void paint(Canvas canvas, Size size) {
    final m = data['matrix'] as List;
    final rotation = (data['rotation'] as num).toDouble();
    Offset at(List p) => amApply(m, p) * k;
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    if (!dragging) {
      final o = data['outline'] as Map<String, dynamic>;
      final knots = (o['knots'] as List).cast<List>();
      // The outline is already in scene pixels.
      Offset at(List p) =>
          Offset((p[0] as num).toDouble(), (p[1] as num).toDouble()) * k;
      final path = Path();
      for (var i = 0; i < knots.length; i++) {
        final kn = knots[i];
        if (i == 0) {
          final p = at(kn[0] as List);
          path.moveTo(p.dx, p.dy);
        }
        final next = i + 1 < knots.length
            ? knots[i + 1]
            : o['closed'] == true
            ? knots[0]
            : null;
        if (next == null) break;
        final to = at(next[0] as List);
        if (kn[2] == null && next[1] == null) {
          path.lineTo(to.dx, to.dy);
        } else {
          final c1 = at((kn[2] ?? kn[0]) as List);
          final c2 = at((next[1] ?? next[0]) as List);
          path.cubicTo(c1.dx, c1.dy, c2.dx, c2.dy, to.dx, to.dy);
        }
      }
      if (o['closed'] == true) path.close();
      // UIColors: singleSelectionBg black, singleSelectionFg white.
      canvas
        ..drawPath(
          path,
          stroke
            ..color = const Color(0xff000000)
            ..strokeWidth = 2.5 * _u,
        )
        ..drawPath(
          path,
          stroke
            ..color = const Color(0xffffffff)
            ..strokeWidth = 2 * _u,
        );
    }
    final handles = (data['handles'] as List).cast<Map<String, dynamic>>();
    for (final (i, h) in handles.indexed) {
      final on = i == selected;
      if (dragging && !on) continue;
      final p = at(h['pos'] as List);
      final ax = h['axis'] as List;
      final axis = amRot(
        Offset((ax[0] as num).toDouble(), (ax[1] as num).toDouble()),
        rotation,
      );
      final square = h['style'] == 'square';
      void shape(double r, Paint paint) {
        if (!square) return canvas.drawCircle(p, r, paint);
        final a = axis * r, c = Offset(-a.dy, a.dx);
        canvas.drawPath(
          Path()
            ..addPolygon([p - a - c, p - a + c, p + a + c, p + a - c], true),
          paint,
        );
      }

      final fill = Paint()..style = PaintingStyle.fill;
      if (dragging) {
        shape(3 * 5 * _u, fill..color = AmColors.y1.withValues(alpha: 0.25));
      }
      final r = (on ? 6 : 5) * _u;
      shape(r, fill..color = on ? AmColors.y1 : const Color(0xffffffff));
      final black = Paint()
        ..color = const Color(0xff000000)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1 * _u;
      shape(r, black);
      _icon(canvas, h['icon'] as String, p, axis, r, black);
    }
  }

  /// ShapeElementKt.drawHandleIcon, sized by the handle's radius [f].
  void _icon(
    Canvas canvas,
    String icon,
    Offset p,
    Offset axis,
    double f,
    Paint paint,
  ) {
    final a = axis * f, c = Offset(-a.dy, a.dx);
    final thin = paint..strokeWidth = f / 8;
    switch (icon) {
      case 'dot':
        canvas.drawCircle(p, f / 2, Paint()..color = paint.color);
      case 'hollow-dot':
        canvas.drawCircle(p, f / 2, thin);
      case 'grip':
        canvas
          ..drawLine(p - a / 4 - c / 2, p - a / 4 + c / 2, thin)
          ..drawLine(p + a / 4 - c / 2, p + a / 4 + c / 2, thin);
      case 'hollow-arrow':
        canvas
          ..drawLine(p - a / 4 - c / 2, p - a / 2, thin)
          ..drawLine(p - a / 4 + c / 2, p - a / 2, thin)
          ..drawLine(p + a / 4 - c / 2, p + a / 2, thin)
          ..drawLine(p + a / 4 + c / 2, p + a / 2, thin);
      case 'arrow':
        final solid = Paint()..color = paint.color;
        canvas
          ..drawPath(
            Path()..addPolygon([
              p - a / 4 - c / 2,
              p - a / 2,
              p - a / 4 + c / 2,
            ], true),
            solid,
          )
          ..drawPath(
            Path()..addPolygon([
              p + a / 4 - c / 2,
              p + a / 2,
              p + a / 4 + c / 2,
            ], true),
            solid,
          );
    }
  }

  @override
  bool shouldRepaint(AmShapeHandles old) =>
      !identical(old.data, data) ||
      old.k != k ||
      old.selected != selected ||
      old.dragging != dragging;
}
