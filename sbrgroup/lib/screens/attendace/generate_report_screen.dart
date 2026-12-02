import 'package:ajna/screens/api_endpoints.dart';
import 'package:ajna/screens/util.dart';
import 'package:dropdown_button2/dropdown_button2.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:ajna/theme/app_colors.dart';

/// The web's "Generate Report" on the shift attendance list: pick a date range
/// and a site (or all sites), and the server emails the shift attendance Excel
/// to the logged-in user.
///
/// This used to download a month-by-month Excel straight to the phone through
/// `allAttendance?isExportExcel=true`. The web withdrew its download button in
/// favour of the email, and the two produced different files, so the phone
/// now does what the web does.
class GenerateReportScreen extends StatefulWidget {
  final List locations;

  /// No longer used — the emailed report covers every status, as on the web.
  /// Kept so the caller does not change.
  final String? selectedStatus;
  const GenerateReportScreen(
      {Key? key, required this.locations, required this.selectedStatus})
      : super(key: key);

  @override
  State<GenerateReportScreen> createState() => _GenerateReportScreenState();
}

class _GenerateReportScreenState extends State<GenerateReportScreen> {
  DateTime? _startDate;
  DateTime? _endDate;

  /// '0' is "All", as on the web. Null until picked — the web requires a
  /// choice rather than defaulting.
  String? _selectedLocation;

  /// True while the request is out, so a second tap cannot send a second
  /// email.
  bool _isSending = false;

  bool get _isComplete =>
      _startDate != null && _endDate != null && _selectedLocation != null;

  String get _rangeLabel {
    if (_startDate == null || _endDate == null) return 'Select date range';
    final f = DateFormat('d MMM yyyy');
    return _startDate == _endDate
        ? f.format(_startDate!)
        : '${f.format(_startDate!)}  –  ${f.format(_endDate!)}';
  }

  Future<void> _pickRange() async {
    final DateTime now = DateTime.now();
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(now.year - 5),
      lastDate: now,
      initialDateRange: _startDate != null && _endDate != null
          ? DateTimeRange(start: _startDate!, end: _endDate!)
          : null,
      helpText: 'Select report period',
      builder: (context, child) => Theme(
        data: Theme.of(context).copyWith(
          colorScheme: Theme.of(context)
              .colorScheme
              .copyWith(primary: AppColors.primary),
        ),
        child: child!,
      ),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _startDate = picked.start;
      _endDate = picked.end;
    });
  }

  Future<void> _sendReport() async {
    if (!_isComplete) {
      _showMessage('Select all fields',
          'Please choose the date range and location first.');
      return;
    }
    final int? userId = await Util.getUserId();
    if (userId == null) {
      _showMessage('Could not send the report',
          'Your session could not be read. Please log in again.');
      return;
    }

    setState(() => _isSending = true);
    try {
      // Same shape the web sends; the server only reads the date part.
      final fmt = DateFormat("yyyy-MM-dd'T'HH:mm:ss");
      final DateTime start =
          DateTime(_startDate!.year, _startDate!.month, _startDate!.day);
      final DateTime end = DateTime(
          _endDate!.year, _endDate!.month, _endDate!.day, 23, 59, 59);

      final response = await ApiService.mailAttendanceReport(
        startDate: fmt.format(start),
        endDate: fmt.format(end),
        locationId: int.tryParse(_selectedLocation!) ?? 0,
        userId: userId,
      );

      if (response.statusCode == 200) {
        // The server's own sentence, which the web shows too.
        final String message = response.body.trim().isNotEmpty
            ? response.body.trim()
            : 'Attendance report sent to your email successfully.';
        _showMessage('Report on its way', message, popOnClose: true);
      } else {
        debugPrint('Mail report failed: HTTP ${response.statusCode} '
            '${response.body}');
        _showMessage('Could not send the report',
            'Failed to send attendance report. Please try again.');
      }
    } catch (e) {
      debugPrint('Mail report error: $e');
      _showMessage('Could not send the report',
          'Something went wrong. Please check your connection and try again.');
    } finally {
      if (mounted) setState(() => _isSending = false);
    }
  }

  /// Shared dialog for every message this screen raises. [popOnClose] returns
  /// to the report once the user has read a success message.
  void _showMessage(String title, String content, {bool popOnClose = false}) {
    if (!mounted) return;
    showDialog(
      context: context,
      builder: (dialogContext) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(title, style: const TextStyle(fontSize: 17)),
        content: Text(content),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.of(dialogContext).pop();
              if (popOnClose && mounted) Navigator.of(context).pop();
            },
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    double screenWidth = MediaQuery.of(context).size.width;
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        foregroundColor: AppColors.onPrimary,
        elevation: 0,
        // Brand hero gradient — matches CustomAppBar and the home header.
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
          'Generate Report',
          style: TextStyle(
            fontSize: screenWidth > 600 ? 22 : 18,
            color: AppColors.onPrimary,
          ),
        ),
        centerTitle: true,
        iconTheme: const IconThemeData(color: AppColors.onPrimary),
      ),
      backgroundColor: AppColors.bg,
      body: Center(
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.all(24.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Card(
                  elevation: 4,
                  color: AppColors.surface,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16)),
                  child: Padding(
                    padding: const EdgeInsets.all(20.0),
                    child: Column(
                      children: [
                        // Date range — one picker for both ends, so the end
                        // can never fall before the start.
                        InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: _isSending ? null : _pickRange,
                          child: InputDecorator(
                            decoration: InputDecoration(
                              labelText: 'Date range',
                              prefixIcon: const Icon(Icons.date_range,
                                  color: AppColors.primary),
                              suffixIcon: Icon(Icons.expand_more_rounded,
                                  color: AppColors.textSecondary),
                              border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12)),
                              contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 16, vertical: 14),
                            ),
                            child: Text(
                              _rangeLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 15,
                                color: _startDate == null
                                    ? AppColors.textFaint
                                    : AppColors.textPrimary,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 20),
                        DropdownButtonFormField2<String>(
                          // Without this the field sizes itself to the
                          // WIDEST item and overflows the row.
                          isExpanded: true,
                          value: _selectedLocation,
                          decoration: InputDecoration(
                            labelText: 'Location',
                            prefixIcon: const Icon(Icons.location_on,
                                color: AppColors.primary),
                            border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(12)),
                            contentPadding: const EdgeInsets.symmetric(
                                horizontal: 16, vertical: 12),
                          ),
                          hint: Text('Select Location',
                              style: TextStyle(color: AppColors.textFaint)),
                          items: [
                            const DropdownMenuItem(
                              value: '0',
                              child: Text('All sites'),
                            ),
                            ...widget.locations
                                .map<DropdownMenuItem<String>>((loc) {
                              return DropdownMenuItem(
                                value: loc.id.toString(),
                                // Long site names truncate instead of
                                // forcing the field wider than the screen.
                                child: Text(
                                  loc.location,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              );
                            }),
                          ],
                          onChanged: _isSending
                              ? null
                              : (v) => setState(() => _selectedLocation = v),
                          dropdownStyleData: DropdownStyleData(
                            maxHeight: 300,
                            width: screenWidth - 80,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(12.0),
                              color: AppColors.surface,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                // Says up front where the report goes — there is no file on
                // the phone to look for afterwards.
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: AppColors.tint(AppColors.primary, 0.08),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                        color: AppColors.tint(AppColors.primary, 0.18)),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(Icons.mail_outline_rounded,
                          size: 20, color: AppColors.primary),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'The shift attendance report (Excel) will be sent '
                          'to your registered email address.',
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 1.35,
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 28),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    icon: _isSending
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2.2,
                              valueColor: AlwaysStoppedAnimation<Color>(
                                  AppColors.onPrimary),
                            ),
                          )
                        : const Icon(Icons.send_rounded,
                            color: AppColors.onPrimary),
                    label: Text(
                        _isSending ? 'Sending report…' : 'Generate Report',
                        style: const TextStyle(fontSize: 18)),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      foregroundColor: AppColors.onPrimary,
                      disabledBackgroundColor:
                          AppColors.tint(AppColors.primary, 0.35),
                      disabledForegroundColor: AppColors.onPrimary,
                      padding: const EdgeInsets.symmetric(vertical: 18),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      elevation: 4,
                    ),
                    // Disabled until complete, like the web's
                    // [disabled]="excelForm.invalid".
                    onPressed: _isSending || !_isComplete ? null : _sendReport,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
