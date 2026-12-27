import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../theme.dart';
import 'labels.dart' show pdfFailed, pdfUnseen;

const pdfChannel = MethodChannel('schritt/pdf');

// breiter als der Bildschirm, damit die Schrift beim Vergrößern scharf bleibt
const _width = 1800;

Future<(int count, Uint8List png)> _draw(Uint8List pdf, int page) async {
  final drawn = await pdfChannel.invokeMapMethod<String, Object>('page', {'pdf': pdf, 'page': page, 'width': _width});
  return (drawn!['count']! as int, drawn['png']! as Uint8List);
}

// gibt true zurück, wenn von hier geteilt wurde
class PdfViewScreen extends StatefulWidget {
  const PdfViewScreen({super.key, required this.pdf, required this.onShare});

  final Uint8List pdf;
  final Future<void> Function() onShare;

  @override
  State<PdfViewScreen> createState() => _PdfViewScreenState();
}

class _PdfViewScreenState extends State<PdfViewScreen> {
  // wie viele es sind, sagt erst die erste Seite
  var _count = 1;
  var _failed = false;
  var _zoomed = false;
  var _fingers = 0;
  var _busy = false;

  Future<Uint8List?> _page(int page) async {
    try {
      final (count, png) = await _draw(widget.pdf, page);
      if (mounted && count != _count) setState(() => _count = count);
      return png;
    } catch (e) {
      logCause('PDF-Seite nicht gezeichnet', e);
      if (mounted) setState(() => _failed = true);
      return null;
    }
  }

  Future<void> _share() async {
    setState(() => _busy = true);
    try {
      await widget.onShare();
      if (mounted) closeRoute(context, true);
    } catch (e) {
      logCause('PDF nicht geteilt', e);
      if (!mounted) return;
      setState(() => _busy = false);
      snack(context, pdfFailed);
    }
  }

  @override
  Widget build(BuildContext context) {
    final soft = Theme.of(context).textTheme.bodyLarge!.copyWith(color: Palette.of(context).inkSoft);
    return Scaffold(
      appBar: AppBar(title: const Text('PDF ansehen')),
      body: _failed
          ? Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
              child: Semantics(liveRegion: true, child: Text(pdfUnseen, style: soft)),
            )
          : Listener(
              onPointerDown: (_) => setState(() => _fingers++),
              onPointerUp: (_) => setState(() => _fingers--),
              onPointerCancel: (_) => setState(() => _fingers--),
              child: ListView.builder(
                // mit zwei Fingern oder vergrößert bewegt sich die Seite, nicht die Liste
                physics: _zoomed || _fingers > 1 ? const NeverScrollableScrollPhysics() : null,
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                itemCount: _count + 1,
                itemBuilder: (context, i) => i == 0
                    ? Padding(
                        padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
                        child: Text('Mit zwei Fingern wird es größer.', style: soft),
                      )
                    : _Page(
                        key: ValueKey(i),
                        load: () => _page(i - 1),
                        label: 'Seite $i von $_count',
                        onZoom: (zoomed) => setState(() => _zoomed = zoomed),
                      ),
              ),
            ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
          child: FilledButton.icon(
            onPressed: _busy ? null : _share,
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            icon: Icon(Icons.share_rounded, size: iconSize(context)),
            label: const Text('Teilen'),
          ),
        ),
      ),
    );
  }
}

class _Page extends StatefulWidget {
  const _Page({super.key, required this.load, required this.label, required this.onZoom});

  final Future<Uint8List?> Function() load;
  final String label;
  final ValueChanged<bool> onZoom;

  @override
  State<_Page> createState() => _PageState();
}

class _PageState extends State<_Page> {
  final _view = TransformationController();
  Uint8List? _png;

  @override
  void initState() {
    super.initState();
    widget.load().then((png) {
      if (mounted) setState(() => _png = png);
    });
  }

  @override
  void dispose() {
    _view.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: AspectRatio(
      // A4
      aspectRatio: 210 / 297,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Colors.white,
          border: Border.all(color: Palette.of(context).line),
        ),
        child: switch (_png) {
          null => null,
          final png => InteractiveViewer(
            transformationController: _view,
            maxScale: 5,
            onInteractionEnd: (_) => widget.onZoom(_view.value.getMaxScaleOnAxis() > 1.01),
            child: Image.memory(png, semanticLabel: widget.label, fit: BoxFit.fill),
          ),
        },
      ),
    ),
  );
}
