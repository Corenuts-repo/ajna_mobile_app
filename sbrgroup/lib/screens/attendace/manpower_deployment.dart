import 'dart:convert';
import 'dart:math' as math;

import 'package:ajna/screens/api_endpoints.dart';
import 'package:ajna/screens/util.dart';
import 'package:ajna/theme/app_colors.dart';
import 'package:ajna/theme/responsive.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

/// Manpower Deployment — required vs logged-in staff per project for one day,
/// the mobile counterpart of the web dashboard's "Manpower Deployment" section
/// (layout/attendance/teamShiftAttendanceReport).
///
/// Shortfall and Excess Login are worked out here, per role and per shift,
/// rather than read from the backend's `shortfall` field (which counts extra
/// logins as shortfall). A surplus on one shift never cancels a gap on the
/// other, and the Manpower Status filter makes the summary and the list count
/// only the matching records — the same rules as the web.
class ManpowerDeploymentScreen extends StatefulWidget {
  const ManpowerDeploymentScreen({super.key});

  @override
  State<ManpowerDeploymentScreen> createState() =>
      _ManpowerDeploymentScreenState();
}

// -----------------------------------------------------------------------------
// Models
// -----------------------------------------------------------------------------

/// The backend sends counts as a mix of JSON number types (SQL SUMs and
/// COUNTs), so every count is read through this rather than cast.
int _mdInt(dynamic v) {
  if (v == null) return 0;
  if (v is int) return v;
  if (v is num) return v.round();
  return int.tryParse(v.toString()) ??
      double.tryParse(v.toString())?.round() ??
      0;
}

/// Raw required / attended figures, as the API returns them for a project or
/// one of its roles.
class _MdSource {
  final int dayRequired;
  final int dayAttended;
  final int nightRequired;
  final int nightAttended;
  final int requiredCount;
  final int attendedCount;

  const _MdSource({
    required this.dayRequired,
    required this.dayAttended,
    required this.nightRequired,
    required this.nightAttended,
    required this.requiredCount,
    required this.attendedCount,
  });

  factory _MdSource.fromJson(Map<String, dynamic> json) => _MdSource(
        dayRequired: _mdInt(json['dayRequired']),
        dayAttended: _mdInt(json['dayAttended']),
        nightRequired: _mdInt(json['nightRequired']),
        nightAttended: _mdInt(json['nightAttended']),
        requiredCount: _mdInt(json['required']),
        attendedCount: _mdInt(json['attended']),
      );
}

class _MdRole {
  final String roleName;
  final _MdSource figures;

  const _MdRole({required this.roleName, required this.figures});

  factory _MdRole.fromJson(Map<String, dynamic> json) => _MdRole(
        roleName: json['roleName']?.toString() ?? 'Unknown',
        figures: _MdSource.fromJson(json),
      );
}

class _MdProject {
  final int projectId;
  final String projectName;
  final _MdSource figures;
  final List<_MdRole> roles;

  const _MdProject({
    required this.projectId,
    required this.projectName,
    required this.figures,
    required this.roles,
  });

  factory _MdProject.fromJson(Map<String, dynamic> json) {
    final dynamic roles = json['roles'];
    return _MdProject(
      projectId: _mdInt(json['projectId']),
      projectName: json['projectName']?.toString() ?? 'Unknown',
      figures: _MdSource.fromJson(json),
      roles: roles is List
          ? roles
              .whereType<Map<String, dynamic>>()
              .map(_MdRole.fromJson)
              .toList()
          : const [],
    );
  }
}

class _MdShift {
  final int id;
  final String key;
  final String value;

  const _MdShift({required this.id, required this.key, required this.value});
}

class _MdRoleOption {
  final int roleId;
  final String roleName;

  const _MdRoleOption({required this.roleId, required this.roleName});
}

enum _MdStatus { all, shortfall, excess, matched }

/// Counts after the Manpower Status filter is applied — what the summary,
/// project cards and role rows all show.
class _MdCounts {
  int dayRequired = 0;
  int dayAttended = 0;
  int nightRequired = 0;
  int nightAttended = 0;
  int requiredCount = 0;
  int attendedCount = 0;
  int shortfall = 0;
  int excess = 0;

  /// Share of the requirement covered, to one decimal; null when nothing is
  /// required ("Not configured").
  double? get percent => requiredCount == 0
      ? null
      : ((requiredCount - shortfall) * 1000 / requiredCount).round() / 10;

  bool get isEmpty =>
      requiredCount == 0 && attendedCount == 0 && shortfall == 0 && excess == 0;

  void add(_MdCounts o) {
    dayRequired += o.dayRequired;
    dayAttended += o.dayAttended;
    nightRequired += o.nightRequired;
    nightAttended += o.nightAttended;
    requiredCount += o.requiredCount;
    attendedCount += o.attendedCount;
    shortfall += o.shortfall;
    excess += o.excess;
  }
}

class _MdRoleRow {
  final _MdRole role;
  final _MdCounts counts;

  const _MdRoleRow(this.role, this.counts);
}

class _MdProjectRow {
  final _MdProject project;
  final _MdCounts counts;
  final List<_MdRoleRow> roles;

  const _MdProjectRow(this.project, this.counts, this.roles);
}

// -----------------------------------------------------------------------------
// Screen
// -----------------------------------------------------------------------------

class _ManpowerDeploymentScreenState extends State<ManpowerDeploymentScreen> {
  /// Excess Login colour — the web dashboard's purple.
  static const Color _excessColor = Color(0xFF7C3AED);

  /// Shift_Timings keys the backend reads as day and night.
  static const String _dayShiftKey = 'Morning Shift One';
  static const String _nightShiftKey = 'Night Shift';

  int? organizationId;

  DateTime deploymentDate = DateTime.now();
  int projectId = 0; // 0 = every project
  int shiftId = 0; // 0 = both shifts
  int roleId = 0; // 0 = every role
  _MdStatus status = _MdStatus.all;

  List<MapEntry<int, String>> projects = [];
  List<_MdShift> shifts = [];
  List<_MdRoleOption> roles = [];

  List<_MdProject> data = [];
  List<_MdProjectRow> rows = [];
  _MdCounts totals = _MdCounts();

  bool isLoading = true;
  bool loadFailed = false;
  final Set<int> expandedIds = {};

  /// Date, project, shift and role can change faster than the request returns;
  /// only the latest response is applied.
  int _requestId = 0;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    organizationId = await Util.getOrganizationId();
    // Filter options fail quietly — without them a filter just offers "All".
    _fetchProjects();
    _fetchShifts();
    _fetchRoles();
    await fetchDeployment();
  }

  // ---------------------------------------------------------------------------
  // Data
  // ---------------------------------------------------------------------------
  Future<void> _fetchProjects() async {
    if (organizationId == null) return;
    try {
      final response =
          await ApiService.fetchOrgProjectsInOtScreen(organizationId!);
      if (response.statusCode != 200) {
        debugPrint('Deployment projects failed: HTTP ${response.statusCode}');
        return;
      }
      final decoded = jsonDecode(response.body);
      final List<dynamic> list = decoded is List ? decoded : const [];
      if (!mounted) return;
      setState(() {
        projects = list
            .whereType<Map<String, dynamic>>()
            .where((p) => p['projectId'] != null)
            .map((p) => MapEntry(_mdInt(p['projectId']),
                p['projectName']?.toString() ?? 'Unknown'))
            .toList();
      });
    } catch (error) {
      debugPrint('Deployment projects error: $error');
    }
  }

  Future<void> _fetchShifts() async {
    try {
      final response = await ApiService.fetchshiftData();
      if (response.statusCode != 200) {
        debugPrint('Deployment shifts failed: HTTP ${response.statusCode}');
        return;
      }
      final decoded = jsonDecode(response.body);
      final List<dynamic> list = decoded is List ? decoded : const [];
      if (!mounted) return;
      setState(() {
        shifts = list
            .whereType<Map<String, dynamic>>()
            .map((s) => _MdShift(
                  id: _mdInt(s['id']),
                  key: s['commonRefKey']?.toString() ?? '',
                  value: s['commonRefValue']?.toString() ?? '',
                ))
            .where((s) => s.id != 0)
            .toList();
      });
    } catch (error) {
      debugPrint('Deployment shifts error: $error');
    }
  }

  Future<void> _fetchRoles() async {
    if (organizationId == null) return;
    try {
      final response = await ApiService.fetchRoles(organizationId, '0');
      if (response.statusCode != 200) {
        debugPrint('Deployment roles failed: HTTP ${response.statusCode}');
        return;
      }
      final decoded = jsonDecode(response.body);
      final List<dynamic> list = decoded is List ? decoded : const [];
      // The endpoint returns a trailing all-null row; blanks are dropped and
      // ids de-duplicated so "All" (0) stays unique.
      final seen = <int>{};
      final cleaned = <_MdRoleOption>[];
      for (final json in list.whereType<Map<String, dynamic>>()) {
        final int id = _mdInt(json['roleId']);
        final String name = json['roleName']?.toString().trim() ?? '';
        if (id == 0 || name.isEmpty || !seen.add(id)) continue;
        cleaned.add(_MdRoleOption(roleId: id, roleName: name));
      }
      if (!mounted) return;
      setState(() => roles = cleaned);
    } catch (error) {
      debugPrint('Deployment roles error: $error');
    }
  }

  Future<void> fetchDeployment() async {
    if (organizationId == null) {
      setState(() {
        isLoading = false;
        loadFailed = true;
      });
      return;
    }
    final int requestId = ++_requestId;
    setState(() {
      isLoading = true;
      loadFailed = false;
    });

    try {
      final response = await ApiService.fetchManpowerDeployment(
        organizationId!,
        DateFormat('yyyy-MM-dd').format(deploymentDate),
        projectId,
        shiftId,
        roleId.toString(),
      );
      if (!mounted || requestId != _requestId) return;

      if (response.statusCode == 200) {
        final decoded = jsonDecode(response.body);
        final List<dynamic> list = decoded is List ? decoded : const [];
        setState(() {
          data = list
              .whereType<Map<String, dynamic>>()
              .map(_MdProject.fromJson)
              .toList();
          expandedIds.clear();
          _applyStatus();
        });
      } else {
        debugPrint('Manpower deployment failed: HTTP ${response.statusCode} '
            '${response.body}');
        setState(() {
          data = [];
          _applyStatus();
          loadFailed = true;
        });
      }
    } catch (error) {
      debugPrint('Manpower deployment error: $error');
      if (!mounted || requestId != _requestId) return;
      setState(() {
        data = [];
        _applyStatus();
        loadFailed = true;
      });
    } finally {
      if (mounted && requestId == _requestId) {
        setState(() => isLoading = false);
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Counting — the same rules as the web dashboard
  // ---------------------------------------------------------------------------

  /// Counts one project or role. Each shift is judged on its own: under
  /// Shortfall only a shift with fewer logins than required is kept, under
  /// Excess Login only a shift with more. Under All everything is kept and
  /// the backend's own required / attended totals are used.
  _MdCounts _count(_MdSource s) {
    bool keep(int required, int attended) {
      switch (status) {
        case _MdStatus.all:
          return true;
        case _MdStatus.shortfall:
          return required > attended;
        case _MdStatus.excess:
          return attended > required;
        case _MdStatus.matched:
          // Exactly the required strength; a shift with nothing required is
          // not a record.
          return required > 0 && attended == required;
      }
    }

    final c = _MdCounts();
    if (keep(s.dayRequired, s.dayAttended)) {
      c.dayRequired = s.dayRequired;
      c.dayAttended = s.dayAttended;
    }
    if (keep(s.nightRequired, s.nightAttended)) {
      c.nightRequired = s.nightRequired;
      c.nightAttended = s.nightAttended;
    }
    c.shortfall = math.max(0, c.dayRequired - c.dayAttended) +
        math.max(0, c.nightRequired - c.nightAttended);
    c.excess = math.max(0, c.dayAttended - c.dayRequired) +
        math.max(0, c.nightAttended - c.nightRequired);

    if (status == _MdStatus.all) {
      c.requiredCount = s.requiredCount;
      c.attendedCount = s.attendedCount;
    } else {
      c.requiredCount = c.dayRequired + c.nightRequired;
      c.attendedCount = c.dayAttended + c.nightAttended;
    }
    return c;
  }

  bool _matches(_MdCounts c) {
    switch (status) {
      case _MdStatus.all:
        return true;
      case _MdStatus.shortfall:
        return c.shortfall > 0;
      case _MdStatus.excess:
        return c.excess > 0;
      case _MdStatus.matched:
        // Only matched shifts were kept, so anything required is a match.
        return c.requiredCount > 0;
    }
  }

  _MdProjectRow _buildRow(_MdProject project) {
    if (project.roles.isEmpty) {
      return _MdProjectRow(project, _count(project.figures), const []);
    }

    final roleRows = <_MdRoleRow>[];
    for (final role in project.roles) {
      final c = _count(role.figures);
      if (status == _MdStatus.all || _matches(c)) {
        roleRows.add(_MdRoleRow(role, c));
      }
    }

    final _MdCounts counts;
    if (status == _MdStatus.all) {
      // The project's own totals, with shortfall / excess summed from its
      // roles so an extra login in one role never covers a gap in another.
      counts = _count(project.figures);
      counts.shortfall = 0;
      counts.excess = 0;
      for (final r in roleRows) {
        counts.shortfall += r.counts.shortfall;
        counts.excess += r.counts.excess;
      }
    } else {
      counts = _MdCounts();
      for (final r in roleRows) {
        counts.add(r.counts);
      }
    }
    return _MdProjectRow(project, counts, roleRows);
  }

  /// Rebuilds the list and the totals from [data] — no new request, the
  /// status filter works on what is already loaded.
  void _applyStatus() {
    final built = data.map(_buildRow);
    rows = status == _MdStatus.all
        ? built.toList()
        : built.where((r) => _matches(r.counts)).toList();
    final t = _MdCounts();
    for (final r in rows) {
      t.add(r.counts);
    }
    totals = t;
  }

  // ---------------------------------------------------------------------------
  // Labels
  // ---------------------------------------------------------------------------
  /// Matched hides both: every record in it has neither shortfall nor excess.
  bool get _showShortfall =>
      status != _MdStatus.excess && status != _MdStatus.matched;
  bool get _showExcess =>
      status != _MdStatus.shortfall && status != _MdStatus.matched;

  String? get _shiftKey {
    if (shiftId == 0) return null;
    final match = shifts.where((s) => s.id == shiftId);
    return match.isEmpty ? null : match.first.key;
  }

  bool get _showDay => _shiftKey != _nightShiftKey;
  bool get _showNight => _shiftKey != _dayShiftKey;

  bool get _isToday {
    final now = DateTime.now();
    return deploymentDate.year == now.year &&
        deploymentDate.month == now.month &&
        deploymentDate.day == now.day;
  }

  String get _projectLabel {
    if (projectId == 0) return 'All projects';
    final match = projects.where((p) => p.key == projectId);
    return match.isEmpty ? 'Project' : match.first.value;
  }

  String _shiftOptionLabel(_MdShift s) {
    if (s.key == _dayShiftKey) return 'Day shift (${s.value})';
    if (s.key == _nightShiftKey) return 'Night shift (${s.value})';
    return '${s.key} ${s.value}'.trim();
  }

  String get _shiftLabel {
    if (shiftId == 0) return 'Both shifts';
    if (_shiftKey == _dayShiftKey) return 'Day shift';
    if (_shiftKey == _nightShiftKey) return 'Night shift';
    final match = shifts.where((s) => s.id == shiftId);
    return match.isEmpty ? 'Shift' : match.first.key;
  }

  String get _roleLabel {
    if (roleId == 0) return 'All roles';
    final match = roles.where((r) => r.roleId == roleId);
    return match.isEmpty ? 'Role' : match.first.roleName;
  }

  static const Map<_MdStatus, String> _statusLabels = {
    _MdStatus.all: 'All',
    _MdStatus.shortfall: 'Shortfall',
    _MdStatus.excess: 'Excess Login',
    _MdStatus.matched: 'Matched',
  };

  String get _statusPillLabel =>
      status == _MdStatus.all ? 'All status' : _statusLabels[status]!;

  String get _statusNote {
    switch (status) {
      case _MdStatus.all:
        return '';
      case _MdStatus.shortfall:
        return ' · Shortfall only';
      case _MdStatus.excess:
        return ' · Excess Login only';
      case _MdStatus.matched:
        return ' · Matched only';
    }
  }

  Color _tone(double? percent) {
    if (percent == null) return AppColors.textFaint;
    if (percent >= 100) return AppColors.success;
    return percent >= 90 ? AppColors.warning : AppColors.danger;
  }

  String _percentLabel(double? percent) {
    if (percent == null) return 'Not configured';
    return percent == percent.roundToDouble()
        ? '${percent.toInt()}%'
        : '${percent.toStringAsFixed(1)}%';
  }

  /// "Day 3/2 · Night 0/0" (logged in / required), trimmed to the shifts on
  /// show.
  String _split(_MdCounts c) => [
        if (_showDay) 'Day ${c.dayAttended}/${c.dayRequired}',
        if (_showNight) 'Night ${c.nightAttended}/${c.nightRequired}',
      ].join(' · ');

  // ---------------------------------------------------------------------------
  // Filters
  // ---------------------------------------------------------------------------
  Widget _filterPill({
    required IconData icon,
    required String label,
    required bool isDefault,
    required VoidCallback onTap,
  }) {
    final Color fg = isDefault ? AppColors.textSecondary : AppColors.primary;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: Material(
        color: isDefault
            ? AppColors.surface
            : AppColors.tint(AppColors.primary, 0.10),
        borderRadius: BorderRadius.circular(20),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Ink(
            padding: const EdgeInsets.fromLTRB(11, 8, 8, 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: isDefault
                    ? AppColors.divider
                    : AppColors.tint(AppColors.primary, 0.22),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 14, color: fg),
                const SizedBox(width: 5),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 130),
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: isDefault ? FontWeight.w500 : FontWeight.w700,
                      color: fg,
                    ),
                  ),
                ),
                Icon(Icons.expand_more_rounded, size: 16, color: fg),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _filterBar() {
    return SizedBox(
      height: 38,
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          _filterPill(
            icon: Icons.event_outlined,
            label: _isToday
                ? 'Today'
                : DateFormat('d MMM yyyy').format(deploymentDate),
            isDefault: _isToday,
            onTap: _pickDate,
          ),
          _filterPill(
            icon: Icons.apartment_rounded,
            label: _projectLabel,
            isDefault: projectId == 0,
            onTap: _openProjectSheet,
          ),
          _filterPill(
            icon: Icons.access_time,
            label: _shiftLabel,
            isDefault: shiftId == 0,
            onTap: _openShiftSheet,
          ),
          _filterPill(
            icon: Icons.filter_alt_outlined,
            label: _statusPillLabel,
            isDefault: status == _MdStatus.all,
            onTap: _openStatusSheet,
          ),
          _filterPill(
            icon: Icons.badge_outlined,
            label: _roleLabel,
            isDefault: roleId == 0,
            onTap: _openRoleSheet,
          ),
        ],
      ),
    );
  }

  Future<void> _showSheet({
    required String title,
    required Widget Function(BuildContext sheetContext) builder,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (sheetContext) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.75,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 10),
              Container(
                width: 38,
                height: 4,
                decoration: BoxDecoration(
                  color: AppColors.divider,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 12, 8, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        title,
                        style: TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w700,
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ),
                    IconButton(
                      icon: Icon(Icons.close, color: AppColors.textSecondary),
                      onPressed: () => Navigator.pop(sheetContext),
                    ),
                  ],
                ),
              ),
              Flexible(child: builder(sheetContext)),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sheetOption({
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? AppColors.primary : AppColors.textPrimary,
                ),
              ),
            ),
            if (selected)
              const Icon(Icons.check_rounded,
                  size: 19, color: AppColors.primary),
          ],
        ),
      ),
    );
  }

  Future<void> _pickDate() async {
    final DateTime now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: deploymentDate,
      firstDate: DateTime(now.year - 5),
      lastDate: now,
      builder: (context, child) => Theme(
        data: Theme.of(context).copyWith(
          colorScheme:
              Theme.of(context).colorScheme.copyWith(primary: AppColors.primary),
        ),
        child: child!,
      ),
    );
    if (picked == null || !mounted) return;
    setState(() => deploymentDate = picked);
    fetchDeployment();
  }

  /// A single-choice sheet with a search box once the list gets long.
  void _openSearchableSheet({
    required String title,
    required String allLabel,
    required String searchHint,
    required List<MapEntry<int, String>> options,
    required int selectedId,
    required ValueChanged<int> onSelected,
  }) {
    String query = '';
    _showSheet(
      title: title,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) {
          final shown = query.isEmpty
              ? options
              : options
                  .where((o) =>
                      o.value.toLowerCase().contains(query.toLowerCase()))
                  .toList();
          void apply(int id) {
            Navigator.pop(sheetContext);
            onSelected(id);
          }

          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (options.length > 6)
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
                  child: TextField(
                    onChanged: (v) => setSheetState(() => query = v),
                    style:
                        TextStyle(fontSize: 14, color: AppColors.textPrimary),
                    decoration: InputDecoration(
                      hintText: searchHint,
                      prefixIcon: const Icon(Icons.search, size: 20),
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(vertical: 12),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: AppColors.divider),
                      ),
                    ),
                  ),
                ),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    _sheetOption(
                      label: allLabel,
                      selected: selectedId == 0,
                      onTap: () => apply(0),
                    ),
                    ...shown.map(
                      (o) => _sheetOption(
                        label: o.value,
                        selected: selectedId == o.key,
                        onTap: () => apply(o.key),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  void _openProjectSheet() => _openSearchableSheet(
        title: 'Project',
        allLabel: 'All projects',
        searchHint: 'Search project',
        options: projects,
        selectedId: projectId,
        onSelected: (id) {
          setState(() => projectId = id);
          fetchDeployment();
        },
      );

  void _openRoleSheet() => _openSearchableSheet(
        title: 'Role',
        allLabel: 'All roles',
        searchHint: 'Search role',
        options: roles.map((r) => MapEntry(r.roleId, r.roleName)).toList(),
        selectedId: roleId,
        onSelected: (id) {
          setState(() => roleId = id);
          fetchDeployment();
        },
      );

  void _openShiftSheet() {
    _showSheet(
      title: 'Shift',
      builder: (sheetContext) {
        void apply(int id) {
          Navigator.pop(sheetContext);
          setState(() => shiftId = id);
          fetchDeployment();
        }

        return ListView(
          shrinkWrap: true,
          children: [
            _sheetOption(
              label: 'Both shifts',
              selected: shiftId == 0,
              onTap: () => apply(0),
            ),
            ...shifts.map(
              (s) => _sheetOption(
                label: _shiftOptionLabel(s),
                selected: shiftId == s.id,
                onTap: () => apply(s.id),
              ),
            ),
          ],
        );
      },
    );
  }

  /// Client-side, like the web: no new request, only the counting changes.
  void _openStatusSheet() {
    _showSheet(
      title: 'Manpower Status',
      builder: (sheetContext) => ListView(
        shrinkWrap: true,
        children: _MdStatus.values
            .map(
              (s) => _sheetOption(
                label: _statusLabels[s]!,
                selected: status == s,
                onTap: () {
                  Navigator.pop(sheetContext);
                  setState(() {
                    status = s;
                    expandedIds.clear();
                    _applyStatus();
                  });
                },
              ),
            )
            .toList(),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Summary
  // ---------------------------------------------------------------------------
  Widget _stat(String label, int value, Color tone) {
    return Expanded(
      child: Column(
        children: [
          Text(
            '$value',
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w800,
              color: tone,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            textAlign: TextAlign.center,
            maxLines: 2,
            style: TextStyle(fontSize: 11, color: AppColors.textSecondary),
          ),
        ],
      ),
    );
  }

  Widget _statDivider() =>
      Container(width: 1, height: 34, color: AppColors.divider);

  Widget _summaryCard() {
    final double? percent = totals.percent;
    final Color tone = _tone(percent);
    final String shiftNote = !_showNight
        ? ' · Day shift'
        : !_showDay
            ? ' · Night shift'
            : '';

    return Container(
      padding: const EdgeInsets.fromLTRB(8, 14, 8, 12),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.divider),
        boxShadow: [
          BoxShadow(
            color: AppColors.shadow,
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _stat('Required Staff', totals.requiredCount,
                  AppColors.textPrimary),
              _statDivider(),
              _stat('Logged-in Staff', totals.attendedCount, AppColors.primary),
              if (_showShortfall) ...[
                _statDivider(),
                _stat('Shortfall', totals.shortfall, AppColors.danger),
              ],
              if (_showExcess) ...[
                _statDivider(),
                _stat('Excess Login', totals.excess, _excessColor),
              ],
            ],
          ),
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(
                value: percent == null ? 0 : (percent / 100).clamp(0.0, 1.0),
                minHeight: 8,
                backgroundColor: AppColors.surfaceAlt,
                valueColor: AlwaysStoppedAnimation<Color>(tone),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '${DateFormat('d MMM yyyy').format(deploymentDate)}'
                    '$shiftNote$_statusNote',
                    style:
                        TextStyle(fontSize: 11.5, color: AppColors.textFaint),
                  ),
                ),
                Text(
                  percent == null
                      ? 'Not configured'
                      : '${_percentLabel(percent)} deployed',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: tone,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Project list
  // ---------------------------------------------------------------------------

  /// A small "2 short" / "1 excess" chip; nothing when the count is 0.
  Widget _gapChip(String text, Color color) {
    return Container(
      margin: const EdgeInsets.only(left: 6),
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: AppColors.tint(color, 0.12),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }

  List<Widget> _gapChips(_MdCounts c) => [
        if (_showShortfall && c.shortfall > 0)
          _gapChip('${c.shortfall} short', AppColors.danger),
        if (_showExcess && c.excess > 0)
          _gapChip('${c.excess} excess', _excessColor),
      ];

  String _roleSummary(_MdProjectRow row) {
    final int total = row.project.roles.length;
    final String roles = '$total role${total == 1 ? '' : 's'}';
    switch (status) {
      case _MdStatus.all:
        return roles;
      case _MdStatus.shortfall:
        return '${row.roles.length} of $roles short';
      case _MdStatus.excess:
        return '${row.roles.length} of $roles over';
      case _MdStatus.matched:
        return '${row.roles.length} of $roles matched';
    }
  }

  Widget _projectCard(_MdProjectRow row) {
    final int id = row.project.projectId;
    final bool expanded = expandedIds.contains(id);
    final bool canExpand = row.roles.isNotEmpty;
    final Color tone = _tone(row.counts.percent);

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.divider),
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            InkWell(
              onTap: !canExpand
                  ? null
                  : () => setState(() {
                        if (!expandedIds.remove(id)) expandedIds.add(id);
                      }),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 12, 12, 12),
                child: Row(
                  children: [
                    Icon(
                      expanded
                          ? Icons.expand_more_rounded
                          : Icons.chevron_right_rounded,
                      size: 22,
                      color: canExpand
                          ? AppColors.textSecondary
                          : AppColors.divider,
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            row.project.projectName,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                              color: AppColors.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Wrap(
                            crossAxisAlignment: WrapCrossAlignment.center,
                            runSpacing: 4,
                            children: [
                              Text(
                                _roleSummary(row),
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: AppColors.textSecondary,
                                ),
                              ),
                              ..._gapChips(row.counts),
                            ],
                          ),
                          const SizedBox(height: 3),
                          Text(
                            _split(row.counts),
                            style: TextStyle(
                                fontSize: 11, color: AppColors.textFaint),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          '${row.counts.attendedCount} / '
                          '${row.counts.requiredCount}',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w800,
                            color: AppColors.textPrimary,
                          ),
                        ),
                        Text(
                          'logged in / required',
                          style: TextStyle(
                              fontSize: 9.5, color: AppColors.textFaint),
                        ),
                        const SizedBox(height: 4),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: AppColors.tint(tone, 0.12),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Text(
                            _percentLabel(row.counts.percent),
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              color: tone,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            if (expanded) ...[
              Divider(height: 1, color: AppColors.divider),
              ...row.roles.map(_roleRow),
              const SizedBox(height: 4),
            ],
          ],
        ),
      ),
    );
  }

  Widget _roleRow(_MdRoleRow r) {
    final c = r.counts;
    return Container(
      margin: const EdgeInsets.fromLTRB(26, 6, 10, 2),
      padding: const EdgeInsets.fromLTRB(10, 4, 2, 4),
      decoration: const BoxDecoration(
        border: Border(left: BorderSide(color: AppColors.primary, width: 3)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  r.role.roleName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                  ),
                ),
                Text(
                  _split(c),
                  style: TextStyle(fontSize: 11, color: AppColors.textFaint),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                '${c.attendedCount} / ${c.requiredCount}',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 2),
              Row(mainAxisSize: MainAxisSize.min, children: _gapChips(c)),
            ],
          ),
        ],
      ),
    );
  }

  Widget _emptyState({
    required IconData icon,
    required String title,
    required String message,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 44, horizontal: 24),
      child: Column(
        children: [
          Icon(icon, size: 46, color: AppColors.textFaint),
          const SizedBox(height: 12),
          Text(
            title,
            style: TextStyle(
              fontSize: 14.5,
              fontWeight: FontWeight.w700,
              color: AppColors.textSecondary,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            message,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12.5, color: AppColors.textFaint),
          ),
        ],
      ),
    );
  }

  Widget _body() {
    if (isLoading && data.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 48),
        child:
            Center(child: CircularProgressIndicator(color: AppColors.primary)),
      );
    }
    if (loadFailed) {
      return _emptyState(
        icon: Icons.cloud_off_rounded,
        title: 'Couldn’t load deployment',
        message: 'Pull down to try again.',
      );
    }
    if (data.isEmpty) {
      return _emptyState(
        icon: Icons.groups_outlined,
        title: 'Nothing to show',
        message: 'No requirement or attendance found for the selected filters.',
      );
    }
    if (rows.isEmpty) {
      return _emptyState(
        icon: Icons.filter_alt_off_outlined,
        title: status == _MdStatus.shortfall
            ? 'No shortfall'
            : status == _MdStatus.matched
                ? 'No exact match'
                : 'No excess login',
        message: status == _MdStatus.shortfall
            ? 'Every role has the staff it needs for the selected filters.'
            : status == _MdStatus.matched
                ? 'No role has logged-in staff exactly matching the '
                    'requirement for the selected filters.'
                : 'No role has more staff logged in than required.',
      );
    }
    return Column(children: rows.map(_projectCard).toList());
  }

  @override
  Widget build(BuildContext context) {
    final double screenWidth = MediaQuery.of(context).size.width;

    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        foregroundColor: AppColors.onPrimary,
        elevation: 0,
        flexibleSpace: Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: AppColors.heroGradient,
              stops: AppColors.heroStops,
            ),
          ),
        ),
        title: Text(
          'Manpower Deployment',
          style: TextStyle(
            fontSize: screenWidth > 600 ? 22 : 18,
            fontWeight: FontWeight.w600,
            color: Colors.white,
          ),
        ),
        centerTitle: true,
        iconTheme: const IconThemeData(color: Colors.white),
      ),
      body: RefreshIndicator(
        onRefresh: fetchDeployment,
        color: AppColors.primary,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.fromLTRB(
              14, 16, 14, 28 + bottomBarInset(context)),
          children: [
            _filterBar(),
            const SizedBox(height: 12),
            _summaryCard(),
            const SizedBox(height: 8),
            // Keeps the list in place while a filter change reloads it.
            SizedBox(
              height: 3,
              child: isLoading && data.isNotEmpty
                  ? const LinearProgressIndicator(color: AppColors.primary)
                  : null,
            ),
            const SizedBox(height: 6),
            _body(),
          ],
        ),
      ),
    );
  }
}
