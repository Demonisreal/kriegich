import 'package:material_ui/material_ui.dart';

import '../theme.dart';
import 'update_panel.dart';
import 'update_run.dart';

class UpdateScreen extends StatelessWidget {
  const UpdateScreen(this.run, {super.key});

  final UpdateRun run;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Updates')),
      body: ListView(
        padding: EdgeInsets.fromLTRB(20, 8, 20, 24 + MediaQuery.paddingOf(context).bottom) + sideInset(context),
        children: [UpdatePanel(run)],
      ),
    );
  }
}

// gesucht wird gleich beim Tippen, sonst stünde drinnen noch mal derselbe Knopf
void openUpdates(BuildContext context, UpdateRun run) {
  if (run.stage is Idle || run.stage is UpToDate || run.stage is Stopped || run.stage is Searching) run.search();
  Navigator.push(context, MaterialPageRoute<void>(builder: (_) => UpdateScreen(run)));
}
