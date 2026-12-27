import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme.dart';
import '../../wake/wake.dart';
import '../history/form_sheet.dart';
import '../wake/lens.dart' show Cam;
import 'scanner.dart';

// ean fehlt, wenn die Nummer nicht stimmt; store heißt, der Laden hat sie selbst vergeben
typedef CodeCheck = ({String? ean, bool store}) Function(String digits);

const _fromStore = 'Diese Nummer hat der Laden selbst vergeben. Geh zurück und trag das Lebensmittel selbst ein.';

// gibt mit pop die geprüfte Nummer zurück, null heißt, Mika ist ohne gegangen
class ScanScreen extends StatefulWidget {
  const ScanScreen({
    super.key,
    required this.check,
    required this.waker,
    this.scanner = CameraScanner.new,
    this.hint = 'Halt nur eine Packung in den Rahmen. Der Strichcode wird von selbst gelesen.',
    this.foreign = _fromStore,
    this.typing = true,
  });

  final CodeCheck check;
  final Waker waker;
  final Scanner Function() scanner;
  final String hint;
  // steht da, wenn der Code zwar lesbar ist, hier aber nicht passt
  final String foreign;
  final bool typing;

  @override
  State<ScanScreen> createState() => _ScanScreenState();
}

class _ScanScreenState extends State<ScanScreen> {
  late Scanner _scanner = widget.scanner();
  late final AppLifecycleListener _life;
  StreamSubscription<String>? _codes;
  var _cam = Cam.starting;
  bool _torch = false;
  bool _store = false;
  Timer? _storeOff;
  // eine belegte Kamera meldet das Paket nicht, das Bild bleibt dann nur schwarz
  Timer? _wait;
  bool _long = false;

  @override
  void initState() {
    super.initState();
    // nicht erst bei onHide: da steht der Klingel-Bildschirm schon und will die Kamera selbst
    _life = AppLifecycleListener(onInactive: _close, onResume: _reopen);
    final life = WidgetsBinding.instance.lifecycleState;
    if (life == null || life == AppLifecycleState.resumed) _open();
  }

  @override
  void dispose() {
    _life.dispose();
    _wait?.cancel();
    _storeOff?.cancel();
    _codes?.cancel();
    _scanner.close();
    super.dispose();
  }

  Future<void> _open() async {
    final scanner = _scanner;
    _codes = scanner.codes.listen(_read);
    Cam cam;
    try {
      cam = await scanner.open() ? Cam.ready : Cam.denied;
    } catch (_) {
      cam = Cam.broken;
    }
    // inzwischen geschlossen: das Ergebnis gehört zu einer alten Kamera
    if (!mounted || !identical(scanner, _scanner)) return;
    setState(() => _cam = cam);
    if (cam == Cam.ready) _watch();
  }

  void _watch() {
    _wait?.cancel();
    _wait = Timer(const Duration(seconds: 15), () => setState(() => _long = true));
  }

  void _close() {
    final old = _scanner;
    _scanner = widget.scanner();
    _codes?.cancel();
    _wait?.cancel();
    _storeOff?.cancel();
    old.close();
    setState(() {
      if (_cam == Cam.ready) _cam = Cam.starting;
      _torch = false;
      _store = false;
      _long = false;
    });
  }

  // hier nie nach dem Recht fragen: die Frage selbst macht die Seite kurz inaktiv, das liefe im Kreis
  Future<void> _reopen() async {
    final scanner = _scanner;
    final allowed = await widget.waker.cameraAllowed();
    if (!mounted || !identical(scanner, _scanner)) return;
    setState(() => _cam = allowed ? Cam.starting : Cam.denied);
    if (allowed) await _open();
  }

  void _retry() {
    _close();
    _reopen();
  }

  void _read(String digits) {
    // die Kamera meldet weiter, auch wenn die Seite schon zugeht oder das Eintippen darüber liegt
    if (!ModalRoute.of(context)!.isCurrent) return;
    final code = widget.check(digits);
    if (code.ean case final ean?) {
      HapticFeedback.mediumImpact();
      Navigator.pop(context, ean);
    } else if (code.store) {
      _watch();
      // die Kamera meldet sie immer wieder, solange die Packung im Bild ist
      _storeOff?.cancel();
      _storeOff = Timer(const Duration(seconds: 8), () => setState(() => _store = false));
      setState(() {
        _store = true;
        _long = false;
      });
    }
  }

  void _torchTo(bool on) {
    setState(() => _torch = on);
    _scanner.torch(on);
  }

  Future<void> _type() async {
    final ean = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (_) => _NumberSheet(check: widget.check),
    );
    if (ean != null && mounted) Navigator.pop(context, ean);
  }

  String get _orType => widget.typing ? ' Du kannst die Nummer auch eintippen.' : '';

  String get _line => switch (_cam) {
    Cam.denied => 'Kriegich darf die Kamera nicht nutzen.$_orType',
    Cam.broken => 'Die Kamera geht gerade nicht.$_orType',
    _ when _store => widget.foreign,
    _ when _long =>
      'Noch nichts erkannt. Versuch es mit Licht oder mehr Abstand${widget.typing ? ', oder tipp die Nummer ein' : ''}.',
    _ => widget.hint,
  };

  @override
  Widget build(BuildContext context) {
    final camera = _cam == Cam.starting || _cam == Cam.ready;

    return Scaffold(
      appBar: AppBar(title: const Text('Scannen')),
      // die Tastatur gehört zum Sheet darüber, das Kamerabild soll dabei stehen bleiben
      resizeToAvoidBottomInset: false,
      body: SafeArea(
        minimum: const EdgeInsets.fromLTRB(20, 4, 20, 16),
        child: Builder(
          builder: (context) => Padding(
            padding: sideInset(context),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // bei großer Schrift schrumpft die Kamera bis 96, dann scrollt nur dieser Teil
                Expanded(
                  child: CustomScrollView(
                    slivers: [
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Semantics(
                              liveRegion: true,
                              child: Text(_line, style: Theme.of(context).textTheme.bodyLarge),
                            ),
                            const SizedBox(height: 16),
                            if (camera)
                              Expanded(
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(minHeight: 96),
                                  child: _picture(),
                                ),
                              )
                            else
                              _buttons(camera: false),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                if (camera) ...[const SizedBox(height: 16), _buttons(camera: true)],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buttons({required bool camera}) {
    final icon = Icon(Icons.dialpad_rounded, size: iconSize(context));
    const word = Text('Nummer eintippen');
    final again = OutlinedButton.icon(
      onPressed: _retry,
      icon: Icon(Icons.refresh_rounded, size: iconSize(context)),
      label: const Text('Noch mal versuchen'),
    );
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        if (widget.typing)
          if (camera)
            OutlinedButton.icon(onPressed: _type, icon: icon, label: word)
          else
            FilledButton.icon(onPressed: _type, icon: icon, label: word),
        switch (_cam) {
          Cam.denied => OutlinedButton.icon(
            onPressed: widget.waker.openAppSettings,
            icon: Icon(Icons.open_in_new_rounded, size: iconSize(context)),
            label: const Text('In Android öffnen'),
          ),
          Cam.broken => again,
          _ => OutlinedButton.icon(
            onPressed: _cam == Cam.ready ? () => _torchTo(!_torch) : null,
            icon: Icon(_torch ? Icons.flashlight_off_rounded : Icons.flashlight_on_rounded, size: iconSize(context)),
            label: Text(_torch ? 'Licht aus' : 'Licht an'),
          ),
        },
        if (_cam == Cam.ready && _long) again,
      ],
    );
  }

  Widget _picture() {
    final p = Palette.of(context);
    return ClipRRect(
      borderRadius: cardRadius,
      child: Stack(
        children: [
          // Positioned, weil das Bild des Pakets keine eigene Höhe nennen kann
          Positioned.fill(child: ExcludeSemantics(child: _scanner.view())),
          Positioned.fill(
            child: _cam == Cam.ready
                ? const _Frame()
                : ColoredBox(
                    color: p.chip,
                    child: Center(
                      child: Text(
                        'Kamera startet …',
                        style: Theme.of(context).textTheme.bodyLarge!.copyWith(color: p.inkSoft),
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

// heller Strich mit dunklem Rand, einer von beiden hebt sich von jedem Bild ab
class _Frame extends StatelessWidget {
  const _Frame();

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 16),
    child: Center(
      child: FractionallySizedBox(
        widthFactor: 0.8,
        child: AspectRatio(
          aspectRatio: 1.6,
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: cardRadius,
              border: Border.all(color: Palette.dark.ground, width: 5),
            ),
            child: Padding(
              padding: const EdgeInsets.all(1),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: cardRadius - BorderRadius.circular(1),
                  border: Border.all(color: Palette.dark.ink, width: 3),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class _NumberSheet extends StatefulWidget {
  const _NumberSheet({required this.check});

  final CodeCheck check;

  @override
  State<_NumberSheet> createState() => _NumberSheetState();
}

class _NumberSheetState extends State<_NumberSheet> {
  final _digits = TextEditingController();
  String? _hint;

  @override
  void initState() {
    super.initState();
    _digits.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _digits.dispose();
    super.dispose();
  }

  void _take() {
    // ein zweiter Tipp träfe beim Zugehen sonst die Seite darunter
    if (_digits.text.isEmpty || !ModalRoute.of(context)!.isCurrent) return;
    final code = widget.check(_digits.text);
    if (code.ean case final ean?) {
      Navigator.pop(context, ean);
    } else {
      setState(
        () => _hint = code.store ? _fromStore : 'Die Nummer stimmt so noch nicht. Vergleich sie mit der Packung.',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;

    return FormSheet(
      changed: _digits.text.isNotEmpty,
      foot: FilledButton.icon(
        onPressed: _digits.text.isEmpty ? null : _take,
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: Icon(Icons.check_rounded, size: iconSize(context)),
        label: const Text('Nummer übernehmen'),
      ),
      children: [
        Semantics(header: true, child: Text('Nummer eintippen', style: type.headlineSmall)),
        const SizedBox(height: 8),
        if (_hint case final hint?)
          Semantics(liveRegion: true, child: Text(hint, style: type.bodyLarge))
        else
          Text(
            'Sie steht unter dem Strichcode und hat meist 13 Ziffern.',
            style: type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft),
          ),
        const SizedBox(height: 16),
        Semantics(
          label: 'Nummer unter dem Strichcode',
          child: TextField(
            controller: _digits,
            autofocus: true,
            keyboardType: TextInputType.number,
            textInputAction: TextInputAction.done,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(13)],
            onSubmitted: (_) => _take(),
            decoration: const InputDecoration(hintText: 'Nur Ziffern'),
          ),
        ),
      ],
    );
  }
}
