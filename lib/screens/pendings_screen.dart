import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app_styles/app_colors.dart';
import '../widgets/app_bar.dart';


class PendingsScreen extends ConsumerStatefulWidget {
  const PendingsScreen({super.key});

  @override
  ConsumerState<PendingsScreen> createState() => _PendingsScreenState();
}

class _PendingsScreenState extends ConsumerState<PendingsScreen> {
  final FlutterLocalNotificationsPlugin _notificationsPlugin =
      FlutterLocalNotificationsPlugin();
  StreamSubscription<QuerySnapshot>? _subscription;
  late Stream<QuerySnapshot> _wasteItemsStream;
  bool _isInitialLoad = true;
  String _selectedCategory = "All";

  final List<String> _categories = ["All", "PLASTIC", "PAPER", "METAL", "OTHERS"];

  @override
  void initState() {
    super.initState();
    _initializeNotifications();
    _setupFirestoreListener();
    _updateStream();
  }

  void _updateStream() {
    // We fetch everything and filter/sort in memory to handle inconsistent schemas
    // (e.g., some docs use 'type'/'time', others 'waste_type'/'timestamp')
    _wasteItemsStream = FirebaseFirestore.instance
        .collection('waste_items')
        .snapshots();
  }

  Future<void> _initializeNotifications() async {
    const AndroidInitializationSettings initializationSettingsAndroid =
        AndroidInitializationSettings('@mipmap/ic_launcher');

    final DarwinInitializationSettings initializationSettingsDarwin =
        DarwinInitializationSettings();

    final InitializationSettings initializationSettings = InitializationSettings(
      android: initializationSettingsAndroid,
      iOS: initializationSettingsDarwin,
    );

    await _notificationsPlugin.initialize(initializationSettings);

    final AndroidFlutterLocalNotificationsPlugin? androidImplementation =
        _notificationsPlugin.resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>();

    await androidImplementation?.requestNotificationsPermission();
  }

  void _setupFirestoreListener() {
    _subscription = FirebaseFirestore.instance
        .collection('waste_items')
        .snapshots()
        .listen((snapshot) {
      if (_isInitialLoad) {
        _isInitialLoad = false;
        return;
      }

      for (var change in snapshot.docChanges) {
        if (change.type == DocumentChangeType.added) {
          final data = change.doc.data();
          String title = "New Waste Item";
          String body = "A new item has been added to the list.";

          if (data is Map<String, dynamic>) {
            if (data.containsKey('type')) {
              body = "${data['type']} added.";
            } else if (data.containsKey('name')) {
              body = "${data['name']} added.";
            }
          }

          _showNotification(title, body);
        }
      }
    });
  }

  Future<void> _showNotification(String title, String body) async {
    const AndroidNotificationDetails androidPlatformChannelSpecifics =
        AndroidNotificationDetails(
      'waste_items_channel_id',
      'Waste Items Notifications',
      channelDescription: 'Notifications for new waste items',
      importance: Importance.max,
      priority: Priority.high,
      showWhen: true,
    );

    const NotificationDetails platformChannelSpecifics =
        NotificationDetails(android: androidPlatformChannelSpecifics);

    // Use current time as ID to stack notifications
    int id = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    await _notificationsPlugin.show(id, title, body, platformChannelSpecifics);
  }

  Future<void> _deleteItem(String docId) async {
    try {
      await FirebaseFirestore.instance
          .collection('waste_items')
          .doc(docId)
          .delete();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error deleting item: $e')),
        );
      }
    }
  }

  Future<void> _launchMaps(double lat, double lng) async {
    final Uri googleMapsUrl = Uri.parse(
        'https://www.google.com/maps/dir/?api=1&destination=$lat,$lng');
    if (await canLaunchUrl(googleMapsUrl)) {
      await launchUrl(googleMapsUrl, mode: LaunchMode.externalApplication);
    } else {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not launch Google Maps')),
        );
      }
    }
  }

  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final appColors = ref.watch(appColorsProvider);

    return Scaffold(
      backgroundColor: appColors.background,
      appBar: AppAppBar(name: "Pendings"),
      body: Column(
        children: [
          // Category Slider
          Container(
            height: 60,
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: _categories.length,
              itemBuilder: (context, index) {
                final category = _categories[index];
                final isSelected = _selectedCategory == category;
                return Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: FilterChip(
                    label: Text(category),
                    selected: isSelected,
                    onSelected: (bool selected) {
                      setState(() {
                        _selectedCategory = category;
                        _updateStream();
                      });
                    },
                    selectedColor: appColors.gold,
                    checkmarkColor: appColors.background,
                    labelStyle: TextStyle(
                      color: isSelected ? appColors.background : appColors.textPrimary,
                      fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                    ),
                    backgroundColor: appColors.background2,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(20),
                      side: BorderSide(
                        color: isSelected ? appColors.gold : appColors.divider,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          Expanded(
            child: StreamBuilder<QuerySnapshot>(
              stream: _wasteItemsStream,
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(20.0),
                      child: Text(
                        "Error: ${snapshot.error}",
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Colors.redAccent, fontSize: 12),
                      ),
                    ),
                  );
                }

                if (snapshot.connectionState == ConnectionState.waiting) {
                  return Center(
                    child: CircularProgressIndicator(color: appColors.gold),
                  );
                }

                final allDocs = snapshot.data!.docs;

                // 1. Sort in memory (Latest first)
                final sortedDocs = allDocs.toList()..sort((a, b) {
                  final aData = a.data() as Map<String, dynamic>;
                  final bData = b.data() as Map<String, dynamic>;
                  
                  final aTime = aData['timestamp'] ?? aData['time'] ?? aData['timestamp'];
                  final bTime = bData['timestamp'] ?? bData['time'] ?? bData['timestamp'];
                  
                  DateTime aDateTime = DateTime.fromMillisecondsSinceEpoch(0);
                  DateTime bDateTime = DateTime.fromMillisecondsSinceEpoch(0);
                  
                  if (aTime is Timestamp) aDateTime = aTime.toDate();
                  if (bTime is Timestamp) bDateTime = bTime.toDate();
                  
                  return bDateTime.compareTo(aDateTime);
                });

                // 2. Filter in memory
                final docs = sortedDocs.where((doc) {
                  if (_selectedCategory == "All") return true;
                  final data = doc.data() as Map<String, dynamic>;
                  final type = (data['waste_type'] ?? data['type'] ?? '').toString().toUpperCase();
                  return type == _selectedCategory.toUpperCase();
                }).toList();

                if (docs.isEmpty) {
                  return Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.search_off, size: 64, color: appColors.textSecondary.withOpacity(0.5)),
                        const SizedBox(height: 16),
                        Text(
                          _selectedCategory == "All" 
                            ? "No items found in 'waste_items'." 
                            : "No $_selectedCategory items found in category.", 
                          style: TextStyle(color: appColors.textPrimary)
                        ),
                        if (allDocs.isNotEmpty && _selectedCategory != "All") ...[
                          const SizedBox(height: 8),
                          Text(
                            "Found ${allDocs.length} items in other categories.",
                            style: TextStyle(fontSize: 12, color: appColors.textSecondary),
                          ),
                          TextButton(
                            onPressed: () => setState(() {
                              _selectedCategory = "All";
                              _updateStream();
                            }),
                            child: const Text("View All Items"),
                          ),
                        ],
                        const SizedBox(height: 20),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 40),
                          child: Text(
                            "Note: List shows both legacy (app) and new (API) formats.",
                            textAlign: TextAlign.center,
                            style: TextStyle(fontSize: 11, color: appColors.textSecondary.withOpacity(0.7)),
                          ),
                        )
                      ],
                    ),
                  );
                }

                return ListView.builder(
                  itemCount: docs.length,
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  itemBuilder: (context, index) {
                    final data = docs[index].data() as Map<String, dynamic>;
                    final String docId = docs[index].id;

                    return WasteItemCard(
                      data: data,
                      docId: docId,
                      appColors: appColors,
                      onDelete: _deleteItem,
                      onMapLaunch: _launchMaps,
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class WasteItemCard extends StatefulWidget {
  final Map<String, dynamic> data;
  final String docId;
  final AppColors appColors;
  final Function(String) onDelete;
  final Function(double, double) onMapLaunch;

  const WasteItemCard({
    super.key,
    required this.data,
    required this.docId,
    required this.appColors,
    required this.onDelete,
    required this.onMapLaunch,
  });

  @override
  State<WasteItemCard> createState() => _WasteItemCardState();
}

class _WasteItemCardState extends State<WasteItemCard> {
  bool _isExpanded = false;

  @override
  Widget build(BuildContext context) {
    // Extract fields with safe fallbacks
    final String imageUrl =
        widget.data['image_data'] ?? widget.data['imageUrl'] ?? widget.data['image_url'] ?? widget.data['image'] ?? '';
    final String type =
        widget.data['waste_type'] ?? widget.data['type'] ?? 'Unknown Type';
    final String quantity = widget.data['quantity']?.toString() ??
        widget.data['qty']?.toString() ??
        '0';
    final String location = widget.data['location'] ?? 'Unknown Location';

    dynamic timeData = widget.data['timestamp'] ?? widget.data['time'] ?? widget.data['timestamp'];
    String timeStr = 'Unknown Time';
    if (timeData is Timestamp) {
      final dt = timeData.toDate();
      // Simple formatting: YYYY-MM-DD
      timeStr = "${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}";
    } else if (timeData is String) {
      timeStr = timeData;
    }

    return Card(
      color: widget.appColors.background2,
      margin: const EdgeInsets.only(bottom: 16),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
      ),
      elevation: 4,
      shadowColor: widget.appColors.shadow,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12.0),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Image Section
                ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: Container(
                    width: 80,
                    height: 80,
                    color: Colors.grey[800],
                    child: imageUrl.isNotEmpty
                        ? (imageUrl.startsWith('data:image') 
                            ? Image.memory(
                                base64Decode(imageUrl.split(',')[1]),
                                width: 80,
                                height: 80,
                                fit: BoxFit.cover,
                                errorBuilder: (context, error, stackTrace) => const Icon(Icons.broken_image, color: Colors.grey),
                              )
                            : Image.network(
                                imageUrl,
                                width: 80,
                                height: 80,
                                fit: BoxFit.cover,
                                errorBuilder: (context, error, stackTrace) {
                                  return const Icon(Icons.image_not_supported,
                                      color: Colors.grey);
                                },
                              ))
                        : const Icon(Icons.image, color: Colors.grey),
                  ),
                ),
                const SizedBox(width: 16),
                // Details Section
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      RichText(
                        text: TextSpan(
                          children: [
                            TextSpan(
                              text: "Type: ",
                              style: TextStyle(
                                color: widget.appColors.textPrimary,
                                fontSize: 14,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            TextSpan(
                              text: type,
                              style: TextStyle(
                                color: widget.appColors.gold,
                                fontSize: 14,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        "Qty(kgs): $quantity",
                        style: TextStyle(
                          color: widget.appColors.textPrimary,
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        "Location: $location",
                        style: TextStyle(
                          color: widget.appColors.textPrimary,
                          fontSize: 13,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 6),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            "Time: $timeStr",
                            style: TextStyle(
                              color: widget.appColors.textPrimary,
                              fontSize: 13,
                            ),
                          ),
                          // View Details Button
                          SizedBox(
                            height: 30,
                            child: ElevatedButton(
                              onPressed: () {
                                setState(() {
                                  _isExpanded = !_isExpanded;
                                });
                              },
                              style: ElevatedButton.styleFrom(
                                backgroundColor: widget.appColors.gold,
                                foregroundColor: widget.appColors.background,
                                padding: const EdgeInsets.symmetric(horizontal: 12),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(20),
                                ),
                              ),
                              child: Text(
                                _isExpanded ? "Close" : "View Details",
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          // Expanded Actions
          if (_isExpanded)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
              decoration: BoxDecoration(
                color: widget.appColors.background.withOpacity(0.1), /* Slightly different bg */
                borderRadius: const BorderRadius.vertical(bottom: Radius.circular(20)),
              ),
              child: Row(
                children: [
                   Expanded(
                    child: ElevatedButton.icon(
                      onPressed: () {
                         final geoLocation = widget.data['geo_location'];
                         if (geoLocation != null && geoLocation is Map) {
                              final lat = geoLocation['latitude'];
                              final lng = geoLocation['longitude'];
                              if (lat != null && lng != null) {
                                widget.onMapLaunch(lat, lng);
                              } else {
                                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Coordinates not available')));
                              }
                          } else {
                              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Location data missing')));
                          }
                      },
                      icon: const Icon(Icons.map, size: 16),
                      label: const Text("Pickup"),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.blueAccent,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(25)),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: () {
                        showDialog(
                          context: context,
                          builder: (BuildContext context) {
                            return AlertDialog(
                              backgroundColor: widget.appColors.background2,
                              title: Text(
                                "Confirm Delete",
                                style: TextStyle(color: widget.appColors.textPrimary),
                              ),
                              content: Text(
                                "Are you sure you want to delete this item?",
                                style: TextStyle(color: widget.appColors.textSecondary),
                              ),
                              actions: [
                                TextButton(
                                  onPressed: () => Navigator.of(context).pop(),
                                  child: Text(
                                    "Cancel",
                                    style: TextStyle(color: widget.appColors.gold),
                                  ),
                                ),
                                TextButton(
                                  onPressed: () {
                                    Navigator.of(context).pop();
                                    widget.onDelete(widget.docId);
                                  },
                                  child: const Text(
                                    "Delete",
                                    style: TextStyle(color: Colors.redAccent),
                                  ),
                                ),
                              ],
                            );
                          },
                        );
                      },
                      icon: const Icon(Icons.delete, size: 16),
                      label: const Text("Delete"),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.redAccent,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(25)),
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
