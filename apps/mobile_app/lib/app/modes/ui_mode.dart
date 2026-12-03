import 'package:flutter/material.dart';

/// 4 structural UI modes with distinct layouts, navigation, and operator ergonomics.
enum UiMode {
  home('home', Icons.home_rounded),
  warehouse('warehouse', Icons.warehouse_rounded),
  pos('pos', Icons.point_of_sale_rounded),
  manager('manager', Icons.admin_panel_settings_rounded);

  const UiMode(this.id, this.icon);

  final String id;
  final IconData icon;
}