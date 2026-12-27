import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/learn.dart';
import '../../theme.dart';
import '../shell/section_card.dart';
import 'morsel_text.dart';

class EarlierMorsels extends StatefulWidget {
  const EarlierMorsels({super.key, required this.db});

  final AppDb db;

  @override
  State<EarlierMorsels> createState() => _EarlierMorselsState();
}

class _EarlierMorselsState extends State<EarlierMorsels> {
  List<MorselRow>? _read;
  Map<String, String> _topics = const {};
  var _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final (read, topics) = await widget.db.transaction(
        () async => (await widget.db.readMorsels(), await widget.db.liveTopics()),
      );
      if (!mounted) return;
      setState(() {
        _failed = false;
        _read = read;
        _topics = {for (final t in topics) t.id: t.name};
      });
    } catch (e) {
      logCause('Frühere Stücke nicht geladen', e);
      if (mounted) setState(() => _failed = true);
    }
  }

  void _open(MorselRow morsel) => Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (context) => Scaffold(
        appBar: AppBar(title: Text(_topics[morsel.topicId] ?? 'Früher gelesen')),
        body: ListView(
          padding: EdgeInsets.fromLTRB(20, 8, 20, 24 + MediaQuery.paddingOf(context).bottom) + sideInset(context),
          children: [MorselText(morsel: morsel)],
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final read = _read;
    final type = Theme.of(context).textTheme;
    final sides = sideInset(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Früher gelesen')),
      body: switch (read) {
        null when _failed => LoadFailed(padding: const EdgeInsets.fromLTRB(16, 8, 16, 0) + sides, onRetry: _load),
        null => null,
        [] => Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0) + sides,
          child: const SoftNote('Hier steht, was du gelesen hast.'),
        ),
        _ => ListView.builder(
          padding: EdgeInsets.only(bottom: 24 + MediaQuery.paddingOf(context).bottom) + sides,
          itemCount: read.length,
          itemBuilder: (context, i) => ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
            title: Text(read[i].title, style: type.titleMedium),
            subtitle: Text(_topics[read[i].topicId] ?? ''),
            trailing: Icon(Icons.chevron_right_rounded, color: Palette.of(context).inkSoft),
            onTap: () => _open(read[i]),
          ),
        ),
      },
    );
  }
}
