import 'package:material_ui/material_ui.dart';

import '../../theme.dart';
import '../../tv/jellyfin.dart';
import '../shell/section_card.dart';

Future<TvSet?> chooseTv(BuildContext context, List<TvSet> sets) => showModalBottomSheet<TvSet>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  sheetAnimationStyle: modalMotion(context),
  builder: (sheet) {
    final type = Theme.of(sheet).textTheme;
    return SafeArea(
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.only(bottom: 12),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Semantics(header: true, child: Text('Wo soll es laufen?', style: type.headlineSmall)),
          ),
          for (final set in sets)
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 20),
              minTileHeight: 60,
              leading: roomForSymbol(sheet) ? const Icon(Icons.tv_rounded) : null,
              title: Text(set.name, style: type.titleMedium),
              subtitle: Text(
                [
                  [set.app, if (set.owner case final owner? when owner.isNotEmpty) 'Konto $owner'].join(' · '),
                  if (set.busy) 'Dort läuft gerade etwas',
                ].join('\n'),
                style: type.bodySmall!.copyWith(color: Palette.of(sheet).inkSoft),
              ),
              onTap: () => closeRoute(sheet, set),
            ),
        ],
      ),
    );
  },
);
