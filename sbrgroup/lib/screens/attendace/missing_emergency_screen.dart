import 'dart:async';
import 'dart:convert';

import 'package:ajna/screens/api_endpoints.dart';
import 'package:ajna/screens/hrm/employee_form_screen.dart';
import 'package:ajna/screens/util.dart';
import 'package:ajna/theme/app_colors.dart';
import 'package:ajna/theme/responsive.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

/// One row of the web's Missing Emergency Details table.
class MissingEmergencyRow {
  final int id;
  final String employeeId;
  final String firstName;
  final String phoneNumber;
  final String departmentName;
  final String designation;
  final String emergencyContactName;
  final String emergencyContactNumber;
  final String adharUrl;

  MissingEmergencyRow({
    required this.id,
    required this.employeeId,
    required this.firstName,
    required this.phoneNumber,
    required this.departmentName,
    required this.designation,
    required this.emergencyContactName,
    required this.emergencyContactNumber,
    required this.adharUrl,
  });

  static String _s(dynamic v) => v?.toString().trim() ?? '';

  factory MissingEmergencyRow.fromJson(Map<String, dynamic> json) {
    return MissingEmergencyRow(
      id: int.tryParse('${json['id']}') ?? 0,
      employeeId: _s(json['employeeId']),
      firstName: _s(json['firstName']),
      phoneNumber: _s(json['phoneNumber']),
      departmentName: _s(json['departmentName']),
      designation: _s(json['designation']),
      emergencyContactName: _s(json['emergencyContactName']),
      emergencyContactNumber: _s(json['emergencyContactNumber']),
      adharUrl: _s(json['adharUrl']),
    );
  }
}

/// Employees who logged in today but have no emergency contact name,
/// emergency contact number or Aadhaar document — the web's
/// `attendance/missingEmergencyDetails` page.
///
/// Opened from the tile on the Attendance Report, which only shows for
/// organisations listed in MED_ALERT_ORGANIZATION_IDS, so the check is not
/// repeated here. The web's four filters become two search boxes: the first
/// searches an employee ID when the input has a digit in it, a name otherwise;
/// the second searches designation (partial match, as on the web).
class MissingEmergencyScreen extends StatefulWidget {
  const MissingEmergencyScreen({Key? key}) : super(key: key);

  @override
  State<MissingEmergencyScreen> createState() => _MissingEmergencyScreenState();
}

class _MissingEmergencyScreenState extends State<MissingEmergencyScreen> {
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _searchController = TextEditingController();
  Timer? _searchDebounce;

  static const int _pageSize = 20;

  int? _organizationId;
  final TextEditingController _designationController = TextEditingController();
  String _search = '';
  String _designation = '';

  List<MissingEmergencyRow> _rows = [];
  int _page = 0;
  int _totalRecords = 0;
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;

  /// Search can change faster than the request returns; only the latest
  /// first page is applied.
  int _requestId = 0;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _bootstrap();
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _searchController.dispose();
    _designationController.dispose();
    _searchDebounce?.cancel();
    super.dispose();
  }

  Future<void> _bootstrap() async {
    _organizationId = await Util.getOrganizationId();
    await _fetch(reset: true);
  }

  void _onScroll() {
    if (_scrollController.position.pixels >=
            _scrollController.position.maxScrollExtent - 120 &&
        !_loading &&
        !_loadingMore &&
        _rows.length < _totalRecords) {
      _loadMore();
    }
  }

  Future<void> _fetch({bool reset = false}) async {
    if (_organizationId == null) {
      setState(() => _loading = false);
      return;
    }
    final int requestId = reset ? ++_requestId : _requestId;
    if (reset) {
      _page = 0;
      setState(() {
        _loading = true;
        _error = null;
      });
    }

    final bool looksLikeId = RegExp(r'\d').hasMatch(_search);
    try {
      final response = await ApiService.fetchMissingEmergencyDetails(
        organizationId: _organizationId!,
        page: _page,
        size: _pageSize,
        employeeId: looksLikeId ? _search : '',
        firstName: looksLikeId ? '' : _search,
        designation: _designation,
      );
      if (!mounted || requestId != _requestId) return;

      if (response.statusCode != 200) {
        debugPrint('Missing emergency: list failed ${response.statusCode} '
            '${response.body}');
        setState(() {
          if (reset) _rows = [];
          _loading = false;
          _error = 'Could not load employees. Please try again.';
        });
        return;
      }

      final decoded = jsonDecode(response.body);
      final List<dynamic> records =
          (decoded is Map && decoded['records'] is List)
              ? decoded['records']
              : const [];
      final fetched = records
          .whereType<Map<String, dynamic>>()
          .map(MissingEmergencyRow.fromJson)
          .toList();

      setState(() {
        if (reset) {
          _rows = fetched;
        } else {
          _rows.addAll(fetched);
        }
        _totalRecords = (decoded is Map && decoded['totalRecords'] != null)
            ? int.tryParse('${decoded['totalRecords']}') ?? _rows.length
            : _rows.length;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      debugPrint('Missing emergency: list error $e');
      if (!mounted || requestId != _requestId) return;
      setState(() {
        if (reset) _rows = [];
        _loading = false;
        _error = 'Could not reach the server. Please check your connection.';
      });
    }
  }

  Future<void> _loadMore() async {
    setState(() => _loadingMore = true);
    _page += 1;
    await _fetch();
    if (!mounted) return;
    setState(() => _loadingMore = false);
  }

  /// Both search boxes share one debounce, so typing in either sends a single
  /// request with both values.
  void _onFiltersChanged() {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 400), () {
      if (!mounted) return;
      setState(() {
        _search = _searchController.text.trim();
        _designation = _designationController.text.trim();
      });
      _fetch(reset: true);
    });
    // Repaint for the clear button straight away.
    setState(() {});
  }

  Future<void> _openEmployee(MissingEmergencyRow row) async {
    if (row.id == 0) return;
    final saved = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => EmployeeFormScreen(employeeRowId: row.id),
      ),
    );
    if (saved == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Employee updated successfully')),
      );
      await _fetch(reset: true);
    }
  }

  Future<void> _call(String phone) async {
    final uri = Uri(scheme: 'tel', path: phone);
    try {
      await launchUrl(uri);
    } catch (e) {
      debugPrint('Missing emergency: call failed $e');
    }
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
          'Missing Emergency Details',
          style: TextStyle(
            fontSize: screenWidth > 600 ? 22 : 18,
            fontWeight: FontWeight.w600,
            color: AppColors.onPrimary,
          ),
        ),
        centerTitle: true,
        iconTheme: const IconThemeData(color: AppColors.onPrimary),
      ),
      body: ContentWidthLimit(
        maxWidth: 760,
        child: Column(
          children: [
            // Fixed above the list, so the search is always one tap away
            // however far down someone has scrolled.
            _topPanel(),
            Expanded(
              child: RefreshIndicator(
                color: AppColors.primary,
                backgroundColor: AppColors.surface,
                onRefresh: () => _fetch(reset: true),
                child: ListView(
                  controller: _scrollController,
                  physics: const AlwaysScrollableScrollPhysics(),
                  // Scrolling the results puts the keyboard away.
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: EdgeInsets.fromLTRB(
                      12, 4, 12, 24 + bottomBarInset(context)),
                  children: _list(),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Summary and search, pinned under the app bar.
  Widget _topPanel() {
    final bool counted = !_loading || _rows.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
      child: Column(
        children: [
          // Headline: how many are left to chase, before any list detail.
          Container(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            decoration: BoxDecoration(
              color: AppColors.tint(AppColors.warning, 0.08),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: AppColors.tint(AppColors.warning, 0.22)),
            ),
            child: Row(
              children: [
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: AppColors.tint(AppColors.warning, 0.16),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(Icons.contact_emergency_outlined,
                      color: AppColors.warning, size: 22),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        counted
                            ? '$_totalRecords employee'
                                '${_totalRecords == 1 ? '' : 's'} to update'
                            : 'Checking…',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                          color: AppColors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Logged in today without an emergency contact or '
                        'Aadhaar. Tap a card to fill it in.',
                        style: TextStyle(
                          fontSize: 11.5,
                          height: 1.3,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          // Two searches in one card, one per line — reads as a single
          // control instead of two stacked boxes.
          Container(
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: AppColors.divider),
              boxShadow: [
                BoxShadow(
                  color: AppColors.shadow,
                  blurRadius: 10,
                  offset: const Offset(0, 3),
                ),
              ],
            ),
            child: Column(
              children: [
                _searchBox(
                  controller: _searchController,
                  hint: 'Name or employee ID',
                  icon: Icons.search_rounded,
                ),
                Divider(height: 1, indent: 48, color: AppColors.divider),
                _searchBox(
                  controller: _designationController,
                  hint: 'Designation',
                  icon: Icons.work_outline_rounded,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _searchBox({
    required TextEditingController controller,
    required String hint,
    required IconData icon,
  }) {
    return TextField(
      controller: controller,
      onChanged: (_) => _onFiltersChanged(),
      textInputAction: TextInputAction.search,
      style: TextStyle(color: AppColors.textPrimary, fontSize: 14),
      decoration: InputDecoration(
        hintText: hint,
        hintStyle: TextStyle(color: AppColors.textFaint, fontSize: 14),
        prefixIcon: Icon(icon, size: 20, color: AppColors.textSecondary),
        suffixIcon: controller.text.isEmpty
            ? null
            : IconButton(
                icon:
                    Icon(Icons.close, size: 18, color: AppColors.textSecondary),
                onPressed: () {
                  controller.clear();
                  _onFiltersChanged();
                },
              ),
        // The card draws the surface; a themed fill would show as a grey
        // band inside it.
        filled: false,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(vertical: 14),
        border: InputBorder.none,
        enabledBorder: InputBorder.none,
        focusedBorder: InputBorder.none,
      ),
    );
  }

  Widget _message(IconData icon, String text) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 48, horizontal: 24),
      child: Column(
        children: [
          Icon(icon, size: 44, color: AppColors.textFaint),
          const SizedBox(height: 12),
          Text(text,
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.textSecondary, fontSize: 14)),
        ],
      ),
    );
  }

  List<Widget> _list() {
    // First load only — a search that is reloading keeps the old rows on
    // screen under a thin bar instead of blanking the list on every keystroke.
    if (_loading && _rows.isEmpty) {
      return [
        const Padding(
          padding: EdgeInsets.all(40),
          child: Center(
              child: CircularProgressIndicator(color: AppColors.primary)),
        ),
      ];
    }
    if (_error != null && _rows.isEmpty) {
      return [
        _message(Icons.cloud_off_rounded, _error!),
        Center(
          child: OutlinedButton.icon(
            onPressed: () => _fetch(reset: true),
            icon: const Icon(Icons.refresh, size: 18),
            label: const Text('Retry'),
            style: OutlinedButton.styleFrom(
              foregroundColor: AppColors.primary,
              side: const BorderSide(color: AppColors.primary),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
            ),
          ),
        ),
      ];
    }
    if (_rows.isEmpty) {
      return [
        _message(
          Icons.verified_user_outlined,
          _search.isEmpty && _designation.isEmpty
              ? 'No employees with missing emergency details today.'
              : 'No employees match the selected filters.',
        ),
      ];
    }

    return [
      SizedBox(
        height: 3,
        child: _loading
            ? const LinearProgressIndicator(color: AppColors.primary)
            : null,
      ),
      const SizedBox(height: 8),
      ..._rows.map(_card),
      if (_loadingMore)
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 20),
          child: Center(
              child: CircularProgressIndicator(color: AppColors.primary)),
        )
      else if (_rows.length < _totalRecords)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Center(
            child: TextButton(
              onPressed: _loadMore,
              child: Text('Load more (${_rows.length} of $_totalRecords)',
                  style: const TextStyle(
                      color: AppColors.primary, fontWeight: FontWeight.w600)),
            ),
          ),
        ),
    ];
  }

  /// Up to two initials for the avatar plate.
  String _initials(String name) {
    final parts = name
        .replaceAll(RegExp(r'[^A-Za-z\s]'), ' ')
        .trim()
        .split(RegExp(r'\s+'))
        .where((p) => p.isNotEmpty)
        .toList();
    if (parts.isEmpty) return '?';
    if (parts.length == 1) return parts.first.substring(0, 1).toUpperCase();
    return (parts.first.substring(0, 1) + parts.last.substring(0, 1))
        .toUpperCase();
  }

  /// One detail that still has to be filled in. Only the missing ones are
  /// drawn: a green tick for a filled field took a whole extra line on most
  /// cards and told the reader nothing to act on.
  Widget _missingChip(IconData icon, String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: AppColors.tint(AppColors.danger, 0.08),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.tint(AppColors.danger, 0.25)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: AppColors.danger),
          const SizedBox(width: 4),
          Text(
            label,
            style: const TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: AppColors.danger,
            ),
          ),
        ],
      ),
    );
  }

  Widget _card(MissingEmergencyRow row) {
    final String subtitle = [
      if (row.employeeId.isNotEmpty) row.employeeId,
      if (row.designation.isNotEmpty) row.designation,
    ].join(' · ');
    final List<Widget> missing = [
      if (row.emergencyContactName.isEmpty)
        _missingChip(Icons.person_outline, 'Contact name'),
      if (row.emergencyContactNumber.isEmpty)
        _missingChip(Icons.phone_outlined, 'Contact number'),
      if (row.adharUrl.isEmpty) _missingChip(Icons.badge_outlined, 'Aadhaar'),
    ];

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _openEmployee(row),
          child: Ink(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.divider),
              boxShadow: [
                BoxShadow(
                  color: AppColors.shadow,
                  blurRadius: 8,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: AppColors.tint(AppColors.warning, 0.14),
                        shape: BoxShape.circle,
                      ),
                      child: Text(
                        _initials(row.firstName),
                        style: const TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: AppColors.warning,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            row.firstName.isEmpty ? '—' : row.firstName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: AppColors.textPrimary,
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          if (subtitle.isNotEmpty)
                            Text(
                              subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  color: AppColors.textSecondary,
                                  fontSize: 12),
                            ),
                          // Own line, so a long designation no longer cuts
                          // the department off mid-word.
                          if (row.departmentName.isNotEmpty)
                            Text(
                              row.departmentName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  color: AppColors.textFaint, fontSize: 11.5),
                            ),
                        ],
                      ),
                    ),
                    if (row.phoneNumber.isNotEmpty) ...[
                      const SizedBox(width: 8),
                      // Compact tonal button: the old bare icon and chevron
                      // took a column of their own down the whole card.
                      Material(
                        color: AppColors.tint(AppColors.primary, 0.10),
                        shape: const CircleBorder(),
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          onTap: () => _call(row.phoneNumber),
                          child: Tooltip(
                            message: 'Call ${row.phoneNumber}',
                            child: const SizedBox(
                              width: 38,
                              height: 38,
                              child: Icon(Icons.call_rounded,
                                  size: 18, color: AppColors.primary),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 10),
                Divider(height: 1, color: AppColors.divider),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            'MISSING',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.6,
                              color: AppColors.textFaint,
                            ),
                          ),
                          ...missing,
                        ],
                      ),
                    ),
                    const SizedBox(width: 6),
                    const Text(
                      'Update',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: AppColors.primary,
                      ),
                    ),
                    const Icon(Icons.chevron_right_rounded,
                        size: 18, color: AppColors.primary),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
