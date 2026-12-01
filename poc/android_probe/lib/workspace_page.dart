import 'package:flutter/material.dart';

import 'document_home.dart';
import 'experiment_page.dart';
import 'probe_strings.dart';

class WorkspacePage extends StatefulWidget {
  const WorkspacePage({
    super.key,
    required this.preferredLocale,
    required this.onLocaleChanged,
  });

  final Locale? preferredLocale;
  final ValueChanged<Locale?> onLocaleChanged;

  @override
  State<WorkspacePage> createState() => _WorkspacePageState();
}

class _WorkspacePageState extends State<WorkspacePage> {
  int _selectedTab = 0;

  @override
  Widget build(BuildContext context) {
    final strings = ProbeStrings.of(context);
    return Scaffold(
      body: IndexedStack(
        index: _selectedTab,
        children: [
          const DocumentHome(),
          const GitProbePage(),
          const _AiPage(),
          _ProfilePage(
            preferredLocale: widget.preferredLocale,
            onLocaleChanged: widget.onLocaleChanged,
          ),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        height: 72,
        selectedIndex: _selectedTab,
        onDestinationSelected: (index) => setState(() => _selectedTab = index),
        destinations: [
          const NavigationDestination(
            icon: Icon(Icons.description_outlined),
            selectedIcon: Icon(Icons.description_rounded),
            label: 'MD',
          ),
          const NavigationDestination(
            icon: Icon(Icons.account_tree_outlined),
            selectedIcon: Icon(Icons.account_tree_rounded),
            label: 'Git',
          ),
          const NavigationDestination(
            icon: Icon(Icons.auto_awesome_outlined),
            selectedIcon: Icon(Icons.auto_awesome_rounded),
            label: 'AI',
          ),
          NavigationDestination(
            icon: const Icon(Icons.person_outline_rounded),
            selectedIcon: const Icon(Icons.person_rounded),
            label: strings.profile,
          ),
        ],
      ),
    );
  }
}

class _AiPage extends StatelessWidget {
  const _AiPage();

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('AI')),
    body: Center(child: Text(ProbeStrings.of(context).aiUnavailable)),
  );
}

class _ProfilePage extends StatelessWidget {
  const _ProfilePage({
    required this.preferredLocale,
    required this.onLocaleChanged,
  });

  final Locale? preferredLocale;
  final ValueChanged<Locale?> onLocaleChanged;

  @override
  Widget build(BuildContext context) {
    final strings = ProbeStrings.of(context);
    final languageName = switch (preferredLocale?.languageCode) {
      'zh' => '简体中文',
      'en' => 'English',
      _ => strings.systemLanguage,
    };
    return Scaffold(
      appBar: AppBar(title: Text(strings.profile)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          PopupMenuButton<String>(
            onSelected: (value) =>
                onLocaleChanged(value == 'system' ? null : Locale(value)),
            itemBuilder: (_) => [
              PopupMenuItem(
                value: 'system',
                child: Text(strings.systemLanguage),
              ),
              const PopupMenuItem(value: 'zh', child: Text('简体中文')),
              const PopupMenuItem(value: 'en', child: Text('English')),
            ],
            child: ListTile(
              leading: const Icon(Icons.language),
              title: Text(strings.languageLabel),
              subtitle: Text(languageName),
              trailing: const Icon(Icons.arrow_drop_down),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.science_outlined),
            title: Text(strings.experiments),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => Navigator.of(context).push<void>(
              MaterialPageRoute(builder: (_) => const ExperimentPage()),
            ),
          ),
        ],
      ),
    );
  }
}
