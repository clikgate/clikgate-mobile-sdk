import 'package:flutter/widgets.dart';

import 'anchors.dart';

/// Marks [child] as an element a tooltip, coach mark or spotlight may point at, under a stable [name] (for example
/// `deposit_button`: a lower-case letter, then up to 59 lower-case letters, digits or `_`). Marketers pick the name
/// in Clikgate. It adds nothing to the layout and records nothing of what is on screen; a name of another shape is
/// never offered as an anchor.
class ClikgateAnchor extends StatefulWidget {
  const ClikgateAnchor({super.key, required this.name, required this.child});

  /// The anchor's stable name.
  final String name;

  final Widget child;

  @override
  State<ClikgateAnchor> createState() => _ClikgateAnchorState();
}

class _ClikgateAnchorState extends State<ClikgateAnchor> implements AnchorHandle {
  @override
  RenderObject? get renderObject => mounted ? context.findRenderObject() : null;

  @override
  void initState() {
    super.initState();
    Anchors.instance.add(widget.name, this);
  }

  @override
  void didUpdateWidget(ClikgateAnchor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.name != widget.name) {
      Anchors.instance.remove(oldWidget.name, this);
      Anchors.instance.add(widget.name, this);
    }
  }

  @override
  void dispose() {
    Anchors.instance.remove(widget.name, this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
