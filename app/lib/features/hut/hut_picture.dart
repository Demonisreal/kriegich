import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../scene/pen.dart';
import '../scene/turn_view.dart';
import 'hut.dart';
import 'hut_colors.dart';
import 'hut_space.dart';

typedef HutRaise = Future<List<Drawn>> Function(HutScene scene);

class HutPicture extends StatefulWidget {
  const HutPicture(this.scene, {super.key, required this.turning, required this.onDrawn, this.raise = hutSpaceAside});

  final HutScene scene;
  final Turning turning;

  /// false, wenn gar kein Bild zustande kam.
  final ValueChanged<bool> onDrawn;
  final HutRaise raise;

  @override
  State<HutPicture> createState() => _HutPictureState();
}

class _HutPictureState extends State<HutPicture> {
  (HutScene, List<Drawn>)? _drawn;
  var _asked = 0;
  var _shown = 0;
  var _failed = false;

  @override
  void initState() {
    super.initState();
    _raise();
  }

  @override
  void didUpdateWidget(HutPicture old) {
    super.didUpdateWidget(old);
    if (old.scene != widget.scene) _raise();
  }

  Future<void> _raise() async {
    final (scene, mine) = (widget.scene, ++_asked);
    try {
      final space = await widget.raise(scene);
      if (!mounted || mine < _shown) return;
      setState(() {
        _drawn = (scene, space);
        _shown = mine;
        _failed = false;
      });
      widget.onDrawn(true);
    } catch (e) {
      logCause('Hütte nicht gezeichnet', e);
      // ein älteres Bild ist besser als keins
      if (!mounted || mine < _asked || _drawn != null) return;
      setState(() => _failed = true);
      widget.onDrawn(false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final HutScene(:parts, :season, :night) = widget.scene;
    final (shown, space) = _drawn ?? (widget.scene, null);
    final picture = TurnView(
      turning: widget.turning,
      scene: space,
      sky: skyOf(shown.season, night: shown.night),
      label: hutSpoken(parts, season, night: night),
    );
    return _failed ? ExcludeSemantics(child: picture) : picture;
  }
}
