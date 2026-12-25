import 'package:flutter/material.dart';

/// Shown instead of the app when this build's server settings are wrong
/// (see Environment.configurationError), so a tester sees why at once
/// instead of an app whose every request fails.
class ConfigErrorApp extends StatelessWidget {
  const ConfigErrorApp({super.key, required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(brightness: Brightness.dark),
      home: Scaffold(
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.build_circle_outlined, size: 40),
                const SizedBox(height: 16),
                const Text(
                  'This build of Skolar is not set up correctly',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 12),
                SelectableText(message, style: const TextStyle(height: 1.4)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
