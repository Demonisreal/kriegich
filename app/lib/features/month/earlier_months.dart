import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/month.dart';
import '../../theme.dart';
import '../../walk/walk.dart';
import '../history/labels.dart' show monthLabel;
import '../shell/section_card.dart';
import 'month_screen.dart';

class EarlierMonths extends StatefulWidget {
  const EarlierMonths({super.key, required this.db, this.addPhoto, this.walker});

  final AppDb db;
  final Future<PickedPhoto?> Function(BuildContext)? addPhoto;
  final Walker? walker;

  @override
  State<EarlierMonths> createState() => _EarlierMonthsState();
}

class _EarlierMonthsState extends State<EarlierMonths> {
  List<String>? _months;
  var _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final months = await widget.db.earlierMonths(await widget.db.today());
      if (!mounted) return;
      setState(() {
        _failed = false;
        _months = months;
      });
    } catch (e) {
      logCause('Frühere Hefte nicht geladen', e);
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _open(String month) async {
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => MonthScreen(db: widget.db, month: month, addPhoto: widget.addPhoto, walker: widget.walker),
      ),
    );
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final months = _months;
    final sides = sideInset(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Frühere Hefte')),
      body: switch (months) {
        null when _failed => LoadFailed(padding: const EdgeInsets.fromLTRB(16, 8, 16, 0) + sides, onRetry: _load),
        null => null,
        [] => Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0) + sides,
          child: const SoftNote('Das erste Heft kommt am Ende dieses Monats.'),
        ),
        _ => ListView.builder(
          padding: EdgeInsets.only(bottom: 24 + MediaQuery.paddingOf(context).bottom) + sides,
          itemCount: months.length,
          itemBuilder: (context, i) => ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 20),
            minTileHeight: 56,
            title: Text(monthLabel(months[i]), style: Theme.of(context).textTheme.titleMedium),
            trailing: Icon(Icons.chevron_right_rounded, color: Palette.of(context).inkSoft),
            onTap: () => _open(months[i]),
          ),
        ),
      },
    );
  }
}
