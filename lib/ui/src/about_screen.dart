import 'package:flutter/material.dart';

import 'colors.dart';
import 'reactor.dart';
import 'scope.dart';
import 'widgets.dart';

class AboutScreen extends StatelessWidget {
  const AboutScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final bool ku = UiScope.of(context).s.isKu;
    return Scaffold(
      body: UiBackground(
        kind: 1,
        child: SafeArea(
          child: Column(
            children: <Widget>[
              HudHeader(
                title: 'TEXO // ABOUT',
                subtitle: ku ? 'دەربارە' : 'About',
                backLabel: ku ? 'گەڕانەوە' : 'Back',
              ),
              const Spacer(),
              const TexoReactor(size: 220, title: 'TEXO'),
              const SizedBox(height: 16),
              const Text('VERSION 1.0.0', style: TextStyle(color: UiColors.inkSoft, letterSpacing: 2)),
              const SizedBox(height: 8),
              Text(
                ku ? 'دروستکراوە بە خۆشەویستی' : 'Made with love',
                style: const TextStyle(color: UiColors.inkFaint),
              ),
              const Spacer(flex: 2),
            ],
          ),
        ),
      ),
    );
  }
}
