import 'package:flutter/material.dart';
import '../models/search_result.dart';

class BoundingBoxOverlayPainter extends CustomPainter {
  final List<VisualObject> visualObjects;
  final Size? imageSize;

  BoundingBoxOverlayPainter({
    required this.visualObjects,
    this.imageSize,
  });

  /// Computes the exact destination rectangle where [BoxFit.contain] renders
  /// an image of [imageSize] inside [containerSize], accounting for letterboxing
  /// or pillarboxing margins.
  static Rect computeDisplayedImageRect(Size? imageSize, Size containerSize) {
    if (containerSize.width <= 0 || containerSize.height <= 0) {
      return Rect.zero;
    }
    if (imageSize != null && imageSize.width > 0 && imageSize.height > 0) {
      final fitted = applyBoxFit(BoxFit.contain, imageSize, containerSize);
      final double drawW = fitted.destination.width;
      final double drawH = fitted.destination.height;
      final double dx = (containerSize.width - drawW) / 2.0;
      final double dy = (containerSize.height - drawH) / 2.0;
      return Rect.fromLTWH(dx, dy, drawW, drawH);
    }
    return Rect.fromLTWH(0.0, 0.0, containerSize.width, containerSize.height);
  }

  /// Projects a single [VisualObject] into the painted [displayedRect] frame.
  static Rect? computePaintRect(
    VisualObject obj,
    Rect displayedRect, {
    Size? imageSize,
  }) {
    if (displayedRect.width <= 0 || displayedRect.height <= 0) return null;

    double nx = obj.normX;
    double ny = obj.normY;
    double nw = obj.normW;
    double nh = obj.normH;

    if ((nw <= 0 || nh <= 0) &&
        obj.width > 0 &&
        obj.height > 0 &&
        imageSize != null &&
        imageSize.width > 0 &&
        imageSize.height > 0) {
      nx = obj.x / imageSize.width;
      ny = obj.y / imageSize.height;
      nw = obj.width / imageSize.width;
      nh = obj.height / imageSize.height;
    }

    if (nw <= 0 || nh <= 0) return null;

    final clampedX = nx.clamp(0.0, 1.0);
    final clampedY = ny.clamp(0.0, 1.0);
    final clampedW = nw.clamp(0.0, 1.0 - clampedX);
    final clampedH = nh.clamp(0.0, 1.0 - clampedY);

    return Rect.fromLTWH(
      displayedRect.left + clampedX * displayedRect.width,
      displayedRect.top + clampedY * displayedRect.height,
      clampedW * displayedRect.width,
      clampedH * displayedRect.height,
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (visualObjects.isEmpty || size.width <= 0 || size.height <= 0) return;

    final displayedRect = computeDisplayedImageRect(imageSize, size);

    final cyanBoxPaint = Paint()
      ..color = const Color(0xFF00E5FF)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5;

    final cyanFillPaint = Paint()
      ..color = const Color(0x2A00E5FF)
      ..style = PaintingStyle.fill;

    final yellowBoxPaint = Paint()
      ..color = const Color(0xFFFFB300)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5;

    final yellowFillPaint = Paint()
      ..color = const Color(0x60FFE600)
      ..style = PaintingStyle.fill;

    final yellowGlowPaint = Paint()
      ..color = const Color(0x35FFEA00)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4.5;

    final cornerPaint = Paint()
      ..color = const Color(0xFFFFEA00)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.5
      ..strokeCap = StrokeCap.square;

    for (final obj in visualObjects) {
      final isTextHighlight = obj.type == 'text_highlight';
      final isVisualMatch = obj.label.startsWith('Visual Match:') ||
          obj.data.startsWith('Visual Match:');
      final isHighlighted = isTextHighlight || isVisualMatch;
      var rect = computePaintRect(obj, displayedRect, imageSize: imageSize);
      if (rect == null) continue;

      if (isTextHighlight) {
        if (rect.height < 10.0 || rect.width < 14.0) {
          rect = Rect.fromCenter(
            center: rect.center,
            width: rect.width < 14.0 ? 14.0 : rect.width + 2.0,
            height: rect.height < 10.0 ? 10.0 : rect.height + 2.0,
          );
        }
      }

      final currentFill = isHighlighted ? yellowFillPaint : cyanFillPaint;
      final currentBox = isHighlighted ? yellowBoxPaint : cyanBoxPaint;

      if (isHighlighted) {
        canvas.drawRRect(
            RRect.fromRectAndRadius(rect, const Radius.circular(2)),
            yellowGlowPaint);
      }
      canvas.drawRRect(
          RRect.fromRectAndRadius(rect, const Radius.circular(2)), currentFill);
      canvas.drawRRect(
          RRect.fromRectAndRadius(rect, const Radius.circular(2)), currentBox);

      final cornerLen = (rect.width * 0.25).clamp(4.0, 14.0);

      // Top-Left
      canvas.drawLine(
          rect.topLeft, rect.topLeft + Offset(cornerLen, 0), cornerPaint);
      canvas.drawLine(
          rect.topLeft, rect.topLeft + Offset(0, cornerLen), cornerPaint);

      // Top-Right
      canvas.drawLine(
          rect.topRight, rect.topRight + Offset(-cornerLen, 0), cornerPaint);
      canvas.drawLine(
          rect.topRight, rect.topRight + Offset(0, cornerLen), cornerPaint);

      // Bottom-Left
      canvas.drawLine(
          rect.bottomLeft, rect.bottomLeft + Offset(cornerLen, 0), cornerPaint);
      canvas.drawLine(rect.bottomLeft, rect.bottomLeft + Offset(0, -cornerLen),
          cornerPaint);

      // Bottom-Right
      canvas.drawLine(rect.bottomRight,
          rect.bottomRight + Offset(-cornerLen, 0), cornerPaint);
      canvas.drawLine(rect.bottomRight,
          rect.bottomRight + Offset(0, -cornerLen), cornerPaint);
    }
  }

  @override
  bool shouldRepaint(covariant BoundingBoxOverlayPainter oldDelegate) {
    return oldDelegate.visualObjects != visualObjects ||
        oldDelegate.imageSize != imageSize;
  }
}
