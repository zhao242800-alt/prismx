import 'package:prism_ui/icons/icons.dart';

abstract final class AppGlyphs {
  static const download = Glyph([
    GlyphPolyline([
      GlyphVertex(12, 4),
      GlyphVertex(12, 15),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(7.5, 10.5),
      GlyphVertex(12, 15, 0.4),
      GlyphVertex(16.5, 10.5),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(5, 19.5),
      GlyphVertex(19, 19.5),
    ], role: GlyphRole.line),
  ]);

  static const history = Glyph([
    GlyphCircle(12, 12, 8.2, role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(12, 7.5),
      GlyphVertex(12, 12.2, 0.3),
      GlyphVertex(15.2, 14.2),
    ], role: GlyphRole.line),
  ]);

  static const settings = Glyph([
    GlyphPolyline([GlyphVertex(4, 7), GlyphVertex(7, 7)], role: GlyphRole.line),
    GlyphCircle(9.2, 7, 2.2, role: GlyphRole.line),
    GlyphPolyline([GlyphVertex(11.4, 7), GlyphVertex(20, 7)], role: GlyphRole.line),
    GlyphPolyline([GlyphVertex(4, 12), GlyphVertex(12.6, 12)], role: GlyphRole.line),
    GlyphCircle(14.8, 12, 2.2, role: GlyphRole.line),
    GlyphPolyline([GlyphVertex(17, 12), GlyphVertex(20, 12)], role: GlyphRole.line),
    GlyphPolyline([GlyphVertex(4, 17), GlyphVertex(8.3, 17)], role: GlyphRole.line),
    GlyphCircle(10.5, 17, 2.2, role: GlyphRole.line),
    GlyphPolyline([GlyphVertex(12.7, 17), GlyphVertex(20, 17)], role: GlyphRole.line),
  ]);

  static const play = Glyph([
    GlyphPolyline([
      GlyphVertex(8, 5.5, 1),
      GlyphVertex(19, 12, 1),
      GlyphVertex(8, 18.5, 1),
    ], closed: true),
  ]);

  static const pause = Glyph([
    GlyphPolyline([
      GlyphVertex(8.5, 5.5),
      GlyphVertex(8.5, 18.5),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(15.5, 5.5),
      GlyphVertex(15.5, 18.5),
    ], role: GlyphRole.line),
  ]);

  static const retry = Glyph([
    GlyphPath('M19.5 12a7.5 7.5 0 1 1-2.2-5.3'),
    GlyphPolyline([
      GlyphVertex(14.5, 4.5),
      GlyphVertex(18.5, 6.8),
      GlyphVertex(15.8, 9.8),
    ], role: GlyphRole.line),
  ]);

  static const trash = Glyph([
    GlyphPolyline([
      GlyphVertex(5, 7),
      GlyphVertex(19, 7),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(7, 7),
      GlyphVertex(8, 19.5, 1),
      GlyphVertex(16, 19.5, 1),
      GlyphVertex(17, 7),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(9.5, 4.5),
      GlyphVertex(14.5, 4.5),
    ], role: GlyphRole.line),
  ]);

  static const share = Glyph([
    GlyphPolyline([
      GlyphVertex(12, 14.5),
      GlyphVertex(12, 4),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(8.2, 7.8),
      GlyphVertex(12, 4, 0.4),
      GlyphVertex(15.8, 7.8),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(5.5, 12.5),
      GlyphVertex(5.5, 19, 1.2),
      GlyphVertex(18.5, 19, 1.2),
      GlyphVertex(18.5, 12.5),
    ], role: GlyphRole.line),
  ]);

  static const link = Glyph([
    GlyphPolyline([
      GlyphVertex(10, 14),
      GlyphVertex(14, 10),
    ], role: GlyphRole.line),
    GlyphPath('M10.5 7.5l2.5-2.5a3.5 3.5 0 0 1 5 5l-2.5 2.5'),
    GlyphPath('M13.5 16.5l-2.5 2.5a3.5 3.5 0 0 1-5-5l2.5-2.5'),
  ]);

  static const folder = Glyph([
    GlyphPolyline([
      GlyphVertex(3.5, 7.5, 1.2),
      GlyphVertex(9.5, 7.5, 0.6),
      GlyphVertex(11.5, 9.5, 0.6),
      GlyphVertex(20.5, 9.5, 1.2),
      GlyphVertex(20.5, 18.5, 1.2),
      GlyphVertex(3.5, 18.5, 1.2),
    ], closed: true),
  ]);

  static const video = Glyph([
    GlyphPolyline([
      GlyphVertex(3.5, 6.5, 1.5),
      GlyphVertex(15.5, 6.5, 1.5),
      GlyphVertex(15.5, 17.5, 1.5),
      GlyphVertex(3.5, 17.5, 1.5),
    ], closed: true),
    GlyphPolyline([
      GlyphVertex(15.5, 10.2),
      GlyphVertex(20.5, 7.5, 0.5),
      GlyphVertex(20.5, 16.5, 0.5),
      GlyphVertex(15.5, 13.8),
    ], closed: true),
  ]);

  static const image = Glyph([
    GlyphPolyline([
      GlyphVertex(4, 5.5, 1.5),
      GlyphVertex(20, 5.5, 1.5),
      GlyphVertex(20, 18.5, 1.5),
      GlyphVertex(4, 18.5, 1.5),
    ], closed: true),
    GlyphCircle(9, 10, 1.6, role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(5, 17.5),
      GlyphVertex(10.5, 12.5, 0.5),
      GlyphVertex(14, 15.5, 0.4),
      GlyphVertex(16.5, 13.2, 0.4),
      GlyphVertex(19.5, 17.5),
    ], role: GlyphRole.line),
  ]);

  static const volume = Glyph([
    GlyphPolyline([
      GlyphVertex(4.5, 9.5),
      GlyphVertex(8.5, 9.5),
      GlyphVertex(13.5, 5.5),
      GlyphVertex(13.5, 18.5),
      GlyphVertex(8.5, 14.5),
      GlyphVertex(4.5, 14.5),
    ], closed: true),
    GlyphPath('M16.5 9a4 4 0 0 1 0 6'),
  ]);

  static const toLandscape = Glyph([
    GlyphPolyline([
      GlyphVertex(3.5, 9.5, 1.5),
      GlyphVertex(17.5, 9.5, 1.5),
      GlyphVertex(17.5, 19, 1.5),
      GlyphVertex(3.5, 19, 1.5),
    ], closed: true),
    GlyphPath('M14.1 5a6.5 6.5 0 0 1 5.9 6.5'),
    GlyphPolyline([
      GlyphVertex(18, 9.3),
      GlyphVertex(20, 11.5),
      GlyphVertex(21.8, 9.3),
    ], role: GlyphRole.line),
  ]);

  static const toPortrait = Glyph([
    GlyphPolyline([
      GlyphVertex(4, 6, 1.5),
      GlyphVertex(13.5, 6, 1.5),
      GlyphVertex(13.5, 20.5, 1.5),
      GlyphVertex(4, 20.5, 1.5),
    ], closed: true),
    GlyphPath('M19.8 12.5a6.2 6.2 0 0 0-4-5.8'),
    GlyphPolyline([
      GlyphVertex(18.4, 6.3),
      GlyphVertex(15.8, 6.7),
      GlyphVertex(17.3, 8.9),
    ], role: GlyphRole.line),
  ]);

  static const shield = Glyph([
    GlyphPolyline([
      GlyphVertex(12, 3.2, 0.8),
      GlyphVertex(19, 6, 1),
      GlyphVertex(18.5, 13.2, 1.2),
      GlyphVertex(12, 20.5, 1),
      GlyphVertex(5.5, 13.2, 1.2),
      GlyphVertex(5, 6, 1),
    ], closed: true),
  ]);

  static const palette = Glyph([
    GlyphCircle(12, 12, 8.2, role: GlyphRole.line),
    GlyphCircle(9, 10, 1.2, role: GlyphRole.line, solid: true),
    GlyphCircle(14.5, 9.5, 1.2, role: GlyphRole.line, solid: true),
    GlyphCircle(15.5, 14, 1.2, role: GlyphRole.line, solid: true),
  ]);

  static const check = Glyph([
    GlyphPolyline([
      GlyphVertex(5.5, 12.5),
      GlyphVertex(10, 17, 0.4),
      GlyphVertex(18.5, 7.5),
    ], role: GlyphRole.line),
  ]);
}
