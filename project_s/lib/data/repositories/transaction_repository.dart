import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../models/transaction_model.dart';
import 'wallet_repository.dart';

class TransactionRepository {
  final FirebaseFirestore _firestore;
  final FirebaseAuth _firebaseAuth;

  TransactionRepository({
    required FirebaseFirestore firestore,
    required FirebaseAuth firebaseAuth,
    WalletRepository? walletRepository,
  }) : _firestore = firestore,
       _firebaseAuth = firebaseAuth;

  User _requireAuthenticatedUser() {
    final User? currentUser = _firebaseAuth.currentUser;
    if (currentUser == null) {
      throw Exception('Người dùng chưa đăng nhập');
    }
    return currentUser;
  }

  void _validateNonEmptyId(String id, String errorMessage) {
    if (id.trim().isEmpty) {
      throw Exception(errorMessage);
    }
  }

  void _validateTransactionInput(TransactionModel transaction) {
    if (transaction.amount.isNaN ||
        transaction.amount.isInfinite ||
        transaction.amount <= 0) {
      throw Exception('Số tiền giao dịch phải lớn hơn 0');
    }
    _validateNonEmptyId(transaction.walletId, 'ID ví không hợp lệ');
    if (transaction.title.trim().isEmpty && transaction.note.trim().isEmpty) {
      throw Exception('Nội dung giao dịch không được để trống');
    }
  }

  Map<String, dynamic> _extractOwnedWalletData(
    DocumentSnapshot<Map<String, dynamic>> walletDoc,
    String userId, {
    String notFoundMessage = 'Ví không tồn tại',
    String forbiddenMessage = 'Không có quyền truy cập ví này',
  }) {
    if (!walletDoc.exists) {
      throw Exception(notFoundMessage);
    }

    final walletData = walletDoc.data();
    if (walletData == null || walletData['userId'] != userId) {
      throw Exception(forbiddenMessage);
    }

    return walletData;
  }

  Future<List<TransactionModel>> getTransactions() async {
    try {
      final User currentUser = _requireAuthenticatedUser();

      final QuerySnapshot snapshot =
          await _firestore
              .collection('transactions')
              .where('userId', isEqualTo: currentUser.uid)
              .get();

      final List<TransactionModel> transactions =
          snapshot.docs
              .map((doc) => TransactionModel.fromFirestore(doc))
              .toList();

      transactions.sort((a, b) {
        int dateComparison = b.date.compareTo(a.date);
        if (dateComparison != 0) return dateComparison;
        return b.createdAt.compareTo(a.createdAt);
      });

      return transactions;
    } on FirebaseException catch (e) {
      throw Exception('Lỗi khi lấy danh sách giao dịch: ${e.message}');
    } catch (e) {
      throw Exception('Lỗi không xác định: $e');
    }
  }

  Future<List<TransactionModel>> getTransactionsByWallet(
    String walletId,
  ) async {
    try {
      final User currentUser = _requireAuthenticatedUser();
      _validateNonEmptyId(walletId, 'ID ví không hợp lệ');

      final QuerySnapshot snapshot =
          await _firestore
              .collection('transactions')
              .where('userId', isEqualTo: currentUser.uid)
              .where('walletId', isEqualTo: walletId)
              .get();

      final List<TransactionModel> transactions =
          snapshot.docs
              .map((doc) => TransactionModel.fromFirestore(doc))
              .toList();

      transactions.sort((a, b) {
        int dateComparison = b.date.compareTo(a.date);
        if (dateComparison != 0) return dateComparison;
        return b.createdAt.compareTo(a.createdAt);
      });

      return transactions;
    } on FirebaseException catch (e) {
      throw Exception('Lỗi khi lấy giao dịch theo ví: ${e.message}');
    } catch (e) {
      throw Exception('Lỗi không xác định: $e');
    }
  }

  Future<List<TransactionModel>> getTransactionsByDateRange(
    DateTime startDate,
    DateTime endDate,
  ) async {
    try {
      final User currentUser = _requireAuthenticatedUser();
      if (startDate.isAfter(endDate)) {
        throw Exception('Ngày bắt đầu không được lớn hơn ngày kết thúc');
      }

      final QuerySnapshot snapshot =
          await _firestore
              .collection('transactions')
              .where('userId', isEqualTo: currentUser.uid)
              .where(
                'date',
                isGreaterThanOrEqualTo: Timestamp.fromDate(startDate),
              )
              .where('date', isLessThanOrEqualTo: Timestamp.fromDate(endDate))
              .get();

      final List<TransactionModel> transactions =
          snapshot.docs
              .map((doc) => TransactionModel.fromFirestore(doc))
              .toList();

      transactions.sort((a, b) {
        int dateComparison = b.date.compareTo(a.date);
        if (dateComparison != 0) return dateComparison;
        return b.createdAt.compareTo(a.createdAt);
      });

      return transactions;
    } on FirebaseException catch (e) {
      throw Exception('Lỗi khi lấy giao dịch theo thời gian: ${e.message}');
    } catch (e) {
      throw Exception('Lỗi không xác định: $e');
    }
  }

  Future<void> addTransaction(TransactionModel transaction) async {
    try {
      final User currentUser = _requireAuthenticatedUser();
      _validateTransactionInput(transaction);

      final DateTime now = DateTime.now();
      final TransactionModel newTransaction = transaction.copyWith(
        userId: currentUser.uid,
        createdAt: now,
        updatedAt: now,
      );

      await _firestore.runTransaction((firestoreTransaction) async {
        final walletRef = _firestore
            .collection('wallets')
            .doc(newTransaction.walletId);
        final walletDoc = await firestoreTransaction.get(walletRef);

        final walletData = _extractOwnedWalletData(walletDoc, currentUser.uid);
        final double currentBalance = (walletData['balance'] ?? 0.0).toDouble();
        final double newBalance =
            currentBalance + _transactionImpact(newTransaction);

        final transactionRef = _firestore.collection('transactions').doc();
        firestoreTransaction.set(transactionRef, newTransaction.toFirestore());

        firestoreTransaction.update(walletRef, {
          'balance': newBalance,
          'updatedAt': Timestamp.fromDate(now),
        });
      });
    } on FirebaseException catch (e) {
      if (e.code == 'permission-denied') {
        throw Exception('Không có quyền thêm giao dịch này');
      } else {
        throw Exception('Lỗi khi thêm giao dịch: ${e.message}');
      }
    } catch (e) {
      throw Exception('Lỗi không xác định: $e');
    }
  }

  Future<void> updateTransaction(TransactionModel transaction) async {
    try {
      _validateNonEmptyId(transaction.id ?? '', 'ID giao dịch không hợp lệ');
      _validateTransactionInput(transaction);
      final User currentUser = _requireAuthenticatedUser();

      await _firestore.runTransaction((firestoreTransaction) async {
        final transactionRef = _firestore
            .collection('transactions')
            .doc(transaction.id);
        final oldDoc = await firestoreTransaction.get(transactionRef);

        if (!oldDoc.exists) {
          throw Exception('Giao dịch không tồn tại');
        }

        final TransactionModel oldTransaction = TransactionModel.fromFirestore(
          oldDoc,
        );

        if (oldTransaction.userId != currentUser.uid) {
          throw Exception('Không có quyền cập nhật giao dịch này');
        }

        _validateNonEmptyId(oldTransaction.walletId, 'ID ví cũ không hợp lệ');

        final oldWalletRef = _firestore
            .collection('wallets')
            .doc(oldTransaction.walletId);
        final oldWalletDoc = await firestoreTransaction.get(oldWalletRef);

        final oldWalletData = _extractOwnedWalletData(
          oldWalletDoc,
          currentUser.uid,
          notFoundMessage: 'Ví cũ không tồn tại',
          forbiddenMessage: 'Không có quyền truy cập ví cũ',
        );

        final DateTime now = DateTime.now();
        final TransactionModel updatedTransaction = transaction.copyWith(
          userId: oldTransaction.userId,
          createdAt: oldTransaction.createdAt,
          updatedAt: now,
        );

        final double oldImpact = _transactionImpact(oldTransaction);
        final double newImpact = _transactionImpact(updatedTransaction);

        final bool isSameWallet =
            oldTransaction.walletId == updatedTransaction.walletId;

        if (isSameWallet) {
          final double currentBalance =
              (oldWalletData['balance'] ?? 0.0).toDouble();
          final double newBalance = currentBalance - oldImpact + newImpact;

          firestoreTransaction.update(
            transactionRef,
            updatedTransaction.toFirestore(),
          );
          firestoreTransaction.update(oldWalletRef, {
            'balance': newBalance,
            'updatedAt': Timestamp.fromDate(now),
          });
        } else {
          final newWalletRef = _firestore
              .collection('wallets')
              .doc(updatedTransaction.walletId);
          final newWalletDoc = await firestoreTransaction.get(newWalletRef);

          final newWalletData = _extractOwnedWalletData(
            newWalletDoc,
            currentUser.uid,
            notFoundMessage: 'Ví mới không tồn tại',
            forbiddenMessage: 'Không có quyền truy cập ví mới',
          );

          final double oldWalletCurrentBalance =
              (oldWalletData['balance'] ?? 0.0).toDouble();
          final double oldWalletNewBalance =
              oldWalletCurrentBalance - oldImpact;

          final double newWalletCurrentBalance =
              (newWalletData['balance'] ?? 0.0).toDouble();
          final double newWalletNewBalance =
              newWalletCurrentBalance + newImpact;

          firestoreTransaction.update(
            transactionRef,
            updatedTransaction.toFirestore(),
          );
          firestoreTransaction.update(oldWalletRef, {
            'balance': oldWalletNewBalance,
            'updatedAt': Timestamp.fromDate(now),
          });
          firestoreTransaction.update(newWalletRef, {
            'balance': newWalletNewBalance,
            'updatedAt': Timestamp.fromDate(now),
          });
        }
      });
    } on FirebaseException catch (e) {
      if (e.code == 'permission-denied') {
        throw Exception('Không có quyền cập nhật giao dịch này');
      } else {
        throw Exception('Lỗi khi cập nhật giao dịch: ${e.message}');
      }
    } catch (e) {
      throw Exception('Lỗi không xác định: $e');
    }
  }

  double _transactionImpact(TransactionModel transaction) {
    return transaction.type == TransactionType.income
        ? transaction.amount
        : -transaction.amount;
  }

  Future<void> deleteTransaction(String transactionId) async {
    try {
      _validateNonEmptyId(transactionId, 'ID giao dịch không hợp lệ');
      final User currentUser = _requireAuthenticatedUser();

      await _firestore.runTransaction((firestoreTransaction) async {
        final transactionRef = _firestore
            .collection('transactions')
            .doc(transactionId);
        final doc = await firestoreTransaction.get(transactionRef);

        if (!doc.exists) {
          throw Exception('Giao dịch không tồn tại');
        }

        final TransactionModel transaction = TransactionModel.fromFirestore(
          doc,
        );

        if (transaction.userId != currentUser.uid) {
          throw Exception('Không có quyền xóa giao dịch này');
        }

        _validateNonEmptyId(transaction.walletId, 'ID ví không hợp lệ');

        final walletRef = _firestore
            .collection('wallets')
            .doc(transaction.walletId);
        final walletDoc = await firestoreTransaction.get(walletRef);

        final walletData = _extractOwnedWalletData(walletDoc, currentUser.uid);

        final double currentBalance = (walletData['balance'] ?? 0.0).toDouble();
        final double newBalance =
            currentBalance - _transactionImpact(transaction);

        firestoreTransaction.delete(transactionRef);
        firestoreTransaction.update(walletRef, {
          'balance': newBalance,
          'updatedAt': Timestamp.fromDate(DateTime.now()),
        });
      });
    } on FirebaseException catch (e) {
      if (e.code == 'permission-denied') {
        throw Exception('Không có quyền xóa giao dịch này');
      } else {
        throw Exception('Lỗi khi xóa giao dịch: ${e.message}');
      }
    } catch (e) {
      throw Exception('Lỗi không xác định: $e');
    }
  }

  Future<TransactionModel?> getTransactionById(String transactionId) async {
    try {
      final User currentUser = _requireAuthenticatedUser();
      _validateNonEmptyId(transactionId, 'ID giao dịch không hợp lệ');

      final DocumentSnapshot doc =
          await _firestore.collection('transactions').doc(transactionId).get();

      if (!doc.exists) {
        return null;
      }

      final TransactionModel transaction = TransactionModel.fromFirestore(doc);

      if (transaction.userId != currentUser.uid) {
        throw Exception('Không có quyền truy cập giao dịch này');
      }

      return transaction;
    } on FirebaseException catch (e) {
      throw Exception('Lỗi khi lấy giao dịch: ${e.message}');
    } catch (e) {
      throw Exception('Lỗi không xác định: $e');
    }
  }

  Future<double> getTotalIncome(DateTime startDate, DateTime endDate) async {
    try {
      final transactions = await getTransactionsByDateRange(startDate, endDate);
      double total = 0.0;
      for (final transaction in transactions) {
        if (transaction.type == TransactionType.income) {
          total += transaction.amount;
        }
      }
      return total;
    } catch (e) {
      throw Exception('Lỗi khi tính tổng thu nhập: $e');
    }
  }

  Future<double> getTotalExpense(DateTime startDate, DateTime endDate) async {
    try {
      final transactions = await getTransactionsByDateRange(startDate, endDate);
      double total = 0.0;
      for (final transaction in transactions) {
        if (transaction.type == TransactionType.expense) {
          total += transaction.amount;
        }
      }
      return total;
    } catch (e) {
      throw Exception('Lỗi khi tính tổng chi tiêu: $e');
    }
  }
}
