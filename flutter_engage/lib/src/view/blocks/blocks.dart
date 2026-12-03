import '../../layout/model.dart';
import '../painters.dart';
import 'box.dart';
import 'gauge.dart';
import 'icon.dart';
import 'picture.dart';
import 'words.dart';

/// Puts the finished look of every kind of block in place of the plain one.
void registerBlockPainters(BlockPainters painters) {
  const box = BoxOnlyPainter();
  const words = WordsPainter();
  const gauge = GaugePainter();
  // In the order of the kinds: container, heading, text, image, button, badge, icon, divider, spacer, countdown,
  // progress
  const List<BlockPainter> byKind = [
    box, words, words, PicturePainter(), words, words, IconPainter(), box, NothingPainter(), gauge, gauge, //
  ];
  for (final kind in BlockKind.values) {
    painters.register(kind, byKind[kind.index]);
  }
}
