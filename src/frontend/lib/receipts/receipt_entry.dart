import 'package:flutter/material.dart';

import '../api/auth_repository.dart';
import '../main.dart' show AppColors;
import '../pantry/cookbook.dart';
import 'receipt_scan_screen.dart';

/// What happened in a scan, so the screen behind it knows what to reload.
typedef GroceryScanResult = ({bool saved, bool expenseRecorded});

Future<GroceryScanResult> openGroceryScan(
  BuildContext context,
  AuthRepository auth,
) async =>
    await Navigator.of(context).push<GroceryScanResult>(
      cookbookRoute(context, ReceiptScanScreen(auth: auth)),
    ) ??
    (saved: false, expenseRecorded: false);

/// "Pindai struk belanja", the same row in all three Daftar tabs.
class ScanReceiptEntry extends StatelessWidget {
  const ScanReceiptEntry({super.key, required this.auth, this.onSaved});
  final AuthRepository auth;
  final VoidCallback? onSaved;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    child: Material(
      color: AppColors.paper,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () async {
          final result = await openGroceryScan(context, auth);
          if (result.saved) onSaved?.call();
        },
        child: const Padding(
          padding: EdgeInsets.fromLTRB(16, 12, 10, 12),
          child: Row(
            children: [
              Icon(Icons.receipt_long_outlined, color: AppColors.forest),
              SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Pindai struk belanja',
                      style: TextStyle(
                        color: AppColors.ink,
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    SizedBox(height: 2),
                    Text(
                      'Isi Dapur dan Stok dari foto struk.',
                      style: metaStyle,
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: AppColors.moss),
            ],
          ),
        ),
      ),
    ),
  );
}
