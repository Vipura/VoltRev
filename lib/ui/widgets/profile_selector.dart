import 'package:flutter/material.dart';

import '../../profiles/built_in_profiles.dart';
import '../../profiles/engine_profile.dart';
import '../theme/cockpit_theme.dart';

/// Declarative engine preset selector supporting all 15 built-in presets via a
/// compact horizontal scrollable strip plus a grouped Stock / Tuned / Electric
/// browser sheet.
class ProfileSelector extends StatelessWidget {
  const ProfileSelector({
    required this.selectedProfile,
    required this.onSelect,
    super.key,
  });

  final EngineProfile selectedProfile;
  final ValueChanged<EngineProfile> onSelect;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 54,
      child: Row(
        children: <Widget>[
          Expanded(
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: BuiltInProfiles.all.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (context, index) {
                final profile = BuiltInProfiles.all[index];
                final isSelected = profile.id == selectedProfile.id;
                return _ProfileChip(
                  profile: profile,
                  isSelected: isSelected,
                  onTap: () => onSelect(profile),
                );
              },
            ),
          ),
          const SizedBox(width: 8),
          InkWell(
            onTap: () => _showPresetBrowser(context),
            borderRadius: BorderRadius.circular(12),
            child: Container(
              height: 54,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              decoration: BoxDecoration(
                color: CockpitTheme.surfaceElevated,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: CockpitTheme.border),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  const Icon(
                    Icons.tune_rounded,
                    size: 16,
                    color: CockpitTheme.accentCyan,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'ALL (${BuiltInProfiles.all.length})',
                    style: const TextStyle(
                      fontSize: 9,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.6,
                      color: CockpitTheme.textPrimary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _showPresetBrowser(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: CockpitTheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) {
        return _PresetBrowserSheet(
          selectedProfile: selectedProfile,
          onSelect: (profile) {
            onSelect(profile);
            Navigator.of(sheetContext).pop();
          },
        );
      },
    );
  }
}

class _PresetBrowserSheet extends StatefulWidget {
  const _PresetBrowserSheet({
    required this.selectedProfile,
    required this.onSelect,
  });

  final EngineProfile selectedProfile;
  final ValueChanged<EngineProfile> onSelect;

  @override
  State<_PresetBrowserSheet> createState() => _PresetBrowserSheetState();
}

class _PresetBrowserSheetState extends State<_PresetBrowserSheet> {
  PresetGroup? _activeFilter;

  @override
  Widget build(BuildContext context) {
    final stock = BuiltInProfiles.stockProfiles;
    final tuned = BuiltInProfiles.tunedProfiles;
    final electric = BuiltInProfiles.electricProfiles;

    final showStock =
        _activeFilter == null || _activeFilter == PresetGroup.stock;
    final showTuned =
        _activeFilter == null || _activeFilter == PresetGroup.tuned;
    final showElectric =
        _activeFilter == null || _activeFilter == PresetGroup.electric;

    return SafeArea(
      child: DraggableScrollableSheet(
        initialChildSize: 0.75,
        minChildSize: 0.45,
        maxChildSize: 0.92,
        expand: false,
        builder: (_, scrollController) {
          return Column(
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        const Icon(
                          Icons.speed_rounded,
                          color: CockpitTheme.accentCyan,
                          size: 20,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          'ENGINE PRESETS (${BuiltInProfiles.all.length})',
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 1.4,
                            color: CockpitTheme.textPrimary,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: <Widget>[
                          _FilterPill(
                            label: 'ALL',
                            selected: _activeFilter == null,
                            onTap: () => setState(() => _activeFilter = null),
                          ),
                          const SizedBox(width: 8),
                          _FilterPill(
                            label: 'STOCK',
                            selected: _activeFilter == PresetGroup.stock,
                            onTap: () => setState(
                              () => _activeFilter = PresetGroup.stock,
                            ),
                          ),
                          const SizedBox(width: 8),
                          _FilterPill(
                            label: 'TUNED',
                            selected: _activeFilter == PresetGroup.tuned,
                            onTap: () => setState(
                              () => _activeFilter = PresetGroup.tuned,
                            ),
                          ),
                          const SizedBox(width: 8),
                          _FilterPill(
                            label: 'ELECTRIC',
                            selected: _activeFilter == PresetGroup.electric,
                            onTap: () => setState(
                              () => _activeFilter = PresetGroup.electric,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: ListView(
                  controller: scrollController,
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                  children: <Widget>[
                    if (showStock) ...<Widget>[
                      _SectionHeader(label: 'STOCK (${stock.length})'),
                      const SizedBox(height: 8),
                      for (final profile in stock)
                        _PresetListTile(
                          profile: profile,
                          isSelected: profile.id == widget.selectedProfile.id,
                          onTap: () => widget.onSelect(profile),
                        ),
                      const SizedBox(height: 12),
                    ],
                    if (showTuned) ...<Widget>[
                      _SectionHeader(label: 'TUNED (${tuned.length})'),
                      const SizedBox(height: 8),
                      for (final profile in tuned)
                        _PresetListTile(
                          profile: profile,
                          isSelected: profile.id == widget.selectedProfile.id,
                          onTap: () => widget.onSelect(profile),
                        ),
                      const SizedBox(height: 12),
                    ],
                    if (showElectric) ...<Widget>[
                      _SectionHeader(label: 'ELECTRIC (${electric.length})'),
                      const SizedBox(height: 8),
                      for (final profile in electric)
                        _PresetListTile(
                          profile: profile,
                          isSelected: profile.id == widget.selectedProfile.id,
                          onTap: () => widget.onSelect(profile),
                        ),
                    ],
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _FilterPill extends StatelessWidget {
  const _FilterPill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: selected
              ? CockpitTheme.accentCyan.withValues(alpha: 0.16)
              : CockpitTheme.surfaceElevated,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: selected ? CockpitTheme.accentCyan : CockpitTheme.border,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.9,
            color: selected
                ? CockpitTheme.accentCyan
                : CockpitTheme.textSecondary,
          ),
        ),
      ),
    );
  }
}

class _ProfileChip extends StatelessWidget {
  const _ProfileChip({
    required this.profile,
    required this.isSelected,
    required this.onTap,
  });

  final EngineProfile profile;
  final bool isSelected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final badgeText = profile.soundKind == EngineSoundKind.electric
        ? 'EV'
        : (profile.isTuned ? 'TUNE' : null);
    final badgeColor = profile.soundKind == EngineSoundKind.electric
        ? CockpitTheme.accentCyan
        : CockpitTheme.accentAmber;

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        width: 150,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: isSelected
              ? CockpitTheme.accentCyan.withValues(alpha: 0.14)
              : CockpitTheme.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isSelected ? CockpitTheme.accentCyan : CockpitTheme.border,
            width: isSelected ? 1.5 : 1.0,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    profile.displayName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: isSelected
                          ? CockpitTheme.accentCyan
                          : CockpitTheme.textPrimary,
                    ),
                  ),
                ),
                if (badgeText != null) ...<Widget>[
                  const SizedBox(width: 4),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: badgeColor.withValues(alpha: 0.18),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      badgeText,
                      style: TextStyle(
                        fontSize: 8,
                        fontWeight: FontWeight.w800,
                        color: badgeColor,
                      ),
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 2),
            Text(
              profile.subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 10,
                color: CockpitTheme.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.label});
  final String label;

  @override
  Widget build(BuildContext context) {
    return Text(
      label,
      style: const TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w800,
        letterSpacing: 1.2,
        color: CockpitTheme.textSecondary,
      ),
    );
  }
}

class _PresetListTile extends StatelessWidget {
  const _PresetListTile({
    required this.profile,
    required this.isSelected,
    required this.onTap,
  });

  final EngineProfile profile;
  final bool isSelected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final badge = profile.tuningTag;
    final badgeColor = profile.soundKind == EngineSoundKind.electric
        ? CockpitTheme.accentCyan
        : CockpitTheme.accentAmber;

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: isSelected
                ? CockpitTheme.accentCyan.withValues(alpha: 0.14)
                : CockpitTheme.surfaceElevated,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: isSelected ? CockpitTheme.accentCyan : CockpitTheme.border,
              width: isSelected ? 1.5 : 1.0,
            ),
          ),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Flexible(
                          child: Text(
                            profile.displayName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: isSelected
                                  ? CockpitTheme.accentCyan
                                  : CockpitTheme.textPrimary,
                            ),
                          ),
                        ),
                        if (badge != null) ...<Widget>[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: badgeColor.withValues(alpha: 0.18),
                              borderRadius: BorderRadius.circular(5),
                            ),
                            child: Text(
                              badge.toUpperCase(),
                              style: TextStyle(
                                fontSize: 9,
                                fontWeight: FontWeight.w800,
                                color: badgeColor,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      profile.subtitle,
                      style: const TextStyle(
                        fontSize: 11,
                        color: CockpitTheme.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              if (profile.hasTurbo)
                const Padding(
                  padding: EdgeInsets.only(left: 8),
                  child: Icon(
                    Icons.air_rounded,
                    size: 16,
                    color: CockpitTheme.accentCyan,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
