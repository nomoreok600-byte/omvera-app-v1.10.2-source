import 'dart:math' as math;

import 'package:flutter/material.dart' show Color, Matrix4, Offset, Size;

/// Persisted reader display settings (v1.8.3): in-app brightness
/// dimming + webtoon page gap, shared by the reader chrome sheet
/// and the Settings screen so both read/write the same keys.
class ReaderSettings {
  static const kMode = 'xcomix_reader_mode';
  static const kBrightness = 'xcomix_reader_brightness';
  static const kPageGap = 'xcomix_reader_page_gap';
  static const kAutoScrollSpeed = 'xcomix_reader_auto_scroll_speed';
  static const kReadingDirection = 'xcomix_reader_direction';
  static const kPageFit = 'xcomix_reader_page_fit';
  static const kBackground = 'xcomix_reader_bg';
  static const kWarmth = 'xcomix_reader_warmth';
  static const kEdgeTapChapterNav = 'xcomix_reader_edge_tap_chapter';

  /// Brightness is an in-app dimming overlay, not the OS backlight:
  /// 1.0 = no dimming, [minBrightness] = darkest allowed. The floor
  /// keeps pages readable instead of letting the slider black the
  /// reader out completely.
  static const double minBrightness = 0.25;
  static const double maxBrightness = 1.0;
  static const double defaultBrightness = 1.0;

  /// Webtoon page gap in logical pixels between consecutive pages.
  static const double minPageGap = 0;
  static const double maxPageGap = 32;
  static const double defaultPageGap = 0;

  /// Warm amber eye-comfort tint overlay opacity.
  static const double minWarmth = 0.0;
  static const double maxWarmth = 0.35;
  static const double defaultWarmth = 0.0;

  static const String defaultDirection = 'ltr';
  static const String defaultPageFit = 'contain';
  static const String defaultBackground = 'nearBlack';
  static const bool defaultEdgeTapChapterNav = false;

  static double clampBrightness(double? value) =>
      (value ?? defaultBrightness)
          .clamp(minBrightness, maxBrightness)
          .toDouble();

  static double clampPageGap(double? value) =>
      (value ?? defaultPageGap).clamp(minPageGap, maxPageGap).toDouble();

  static double clampWarmth(double? value) =>
      (value ?? defaultWarmth).clamp(minWarmth, maxWarmth).toDouble();

  static String normalizeDirection(String? value) =>
      value == 'rtl' ? 'rtl' : 'ltr';

  static String normalizePageFit(String? value) => switch (value) {
        'width' => 'width',
        'height' => 'height',
        _ => 'contain',
      };

  static String normalizeBackground(String? value) => switch (value) {
        'black' => 'black',
        'darkGray' => 'darkGray',
        'white' => 'white',
        _ => 'nearBlack',
      };

  static Color backgroundColor(String key) => switch (normalizeBackground(key)) {
        'black' => const Color(0xFF000000),
        'darkGray' => const Color(0xFF1A1C24),
        'white' => const Color(0xFFF6F6F2),
        _ => const Color(0xFF05060D),
      };

  /// Auto-scroll speed in logical pixels per second (webtoon).
  /// Paged mode maps it to a page interval (see
  /// [autoAdvanceInterval]).
  static const double minAutoScrollSpeed = 20;
  static const double maxAutoScrollSpeed = 200;
  static const double defaultAutoScrollSpeed = 60;

  static double clampAutoScrollSpeed(double? value) =>
      (value ?? defaultAutoScrollSpeed)
          .clamp(minAutoScrollSpeed, maxAutoScrollSpeed)
          .toDouble();

  /// Paged auto-advance interval for a speed: slow speed waits
  /// ~12s a page, fast speed ~3s.
  static Duration autoAdvanceInterval(double speed) {
    final s = clampAutoScrollSpeed(speed);
    final seconds = (720 / s).clamp(3.0, 12.0);
    return Duration(milliseconds: (seconds * 1000).round());
  }

  /// Black-overlay opacity for [brightness]: full brightness is a
  /// no-op (0), the floor still leaves the page clearly visible.
  static double dimOpacity(double brightness) =>
      ((1 - clampBrightness(brightness)) * 0.82).clamp(0.0, 0.82).toDouble();
}

/// Zoom math for the reader (v1.8.3), kept pure so the gesture
/// behaviour is unit-testable without a device.
class ReaderZoom {
  static const double minScale = 1.0;
  static const double maxScale = 4.0;

  /// Double-tap target scale: enough to read small bubble text
  /// without losing all context.
  static const double doubleTapScale = 2.5;

  /// Above this the reader counts as "zoomed": scrolling/paging
  /// locks so one finger pans the zoomed page instead.
  static const double zoomedThreshold = 1.05;

  static bool isZoomed(double scale) => scale > zoomedThreshold;

  static double clampScale(double scale) =>
      scale.clamp(minScale, maxScale).toDouble();

  /// Scale currently encoded in a transformation [matrix] (uniform
  /// scale only — the reader never rotates or skews pages).
  static double scaleOf(Matrix4 matrix) => matrix.getMaxScaleOnAxis();

  /// The matrix for zooming to [scale] keeping [focal] (in viewport
  /// coordinates) fixed on screen: translate(focal) · scale ·
  /// translate(-focal). At scale 1 this is the identity.
  static Matrix4 matrixForScale(double scale, Offset focal) {
    final s = clampScale(scale);
    if (s <= minScale) return Matrix4.identity();
    return Matrix4.identity()
      ..translate(focal.dx, focal.dy)
      ..scale(s)
      ..translate(-focal.dx, -focal.dy);
  }

  /// Double-tap toggle: zoomed (or nearly) resets to identity;
  /// otherwise zooms to [doubleTapScale] around the tap point,
  /// clamped so the tap point stays inside the viewport.
  static Matrix4 doubleTapMatrix({
    required double currentScale,
    required Offset tap,
    required Size viewport,
  }) {
    if (isZoomed(currentScale)) return Matrix4.identity();
    final focal = Offset(
      tap.dx.clamp(0.0, math.max(0.0, viewport.width)).toDouble(),
      tap.dy.clamp(0.0, math.max(0.0, viewport.height)).toDouble(),
    );
    return matrixForScale(doubleTapScale, focal);
  }
}
