import 'package:flutter/material.dart';

final themeNotifier = ValueNotifier<ThemeMode>(ThemeMode.system);

ThemeMode themeFromString(String s) => s == 'light'
    ? ThemeMode.light
    : s == 'dark'
        ? ThemeMode.dark
        : ThemeMode.system;

String themeToString(ThemeMode m) => m == ThemeMode.light
    ? 'light'
    : m == ThemeMode.dark
        ? 'dark'
        : 'system';
