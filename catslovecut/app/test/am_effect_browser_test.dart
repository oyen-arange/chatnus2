import 'package:flutter_test/flutter_test.dart';
import 'package:catslovecut/am_effect_browser.dart';

void main() {
  Map<String, dynamic> fx(
    String id,
    String file, {
    String? type,
    String? affinity,
  }) => {
    'id': 'com.alightcreative.effects.$id',
    'file': file,
    'browse': true,
    'type': ?type,
    'affinity': ?affinity,
  };

  test(
    'recommends like RS.aX: type, not on the layer, by affinity, padded to 6',
    () {
      final catalog = [
        fx('tile', 'a.xml'),
        fx('fade', 'b.xml'),
        fx('textprogress', 'c.xml', type: 'text', affinity: 'text!'),
        fx('textspacing', 'd.xml', type: 'text', affinity: 'text!'),
        fx('chromakey', 'e.xml', affinity: 'media'),
        fx('wipe', 'f.xml'),
        fx('oscillate', 'g.xml', affinity: 'transform-animation!'),
        fx('pulsate', 'h.xml'),
        fx('notrecommended', 'i.xml'),
      ];
      String id(String s) => 'com.alightcreative.effects.$s';

      // A shape: no text effects, tile is on it, oscillate needs transform animation; chromakey
      // only partly fits (1) so it sorts last; AM pads from the start of the list, repeats and
      // all.
      expect(
        amRecommend(
          catalog,
          types: ['shader'],
          onLayer: {id('tile')},
          affinity: {},
        ),
        [
          id('fade'),
          id('wipe'),
          id('pulsate'),
          id('chromakey'),
          id('tile'),
          id('fade'),
        ],
      );
      // A text layer takes the text effects; chromakey falls past the sixth.
      expect(
        amRecommend(
          catalog,
          types: ['text', 'shader'],
          onLayer: {},
          affinity: {'text'},
        ),
        [
          id('tile'),
          id('fade'),
          id('textprogress'),
          id('textspacing'),
          id('wipe'),
          id('pulsate'),
        ],
      );
    },
  );

  test('tags like the parser and fixTags', () {
    expect(
      amTags({
        'id': 'com.alightcreative.effects.boxblur',
        'tags': 'blur,raster,nonsense',
        'shader': true,
      }),
      ['blur', 'raster'],
    );
    expect(
      amTags({'id': 'com.alightcreative.effects.repeat.grid', 'shader': true}),
      ['repeat', 'raster', 'membersOnly'],
    );
    expect(
      amTags({
        'id': 'com.alightcreative.effects.x',
        'tags': 'membersOnly',
        'script': 'js',
      }),
      ['propAdjust'],
    );
  });
}
