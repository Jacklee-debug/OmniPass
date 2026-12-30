enum SubscriptionBillingCycle {
  weekly('每周', 52),
  monthly('每月', 12),
  quarterly('每季', 4),
  yearly('每年', 1);

  const SubscriptionBillingCycle(this.label, this.periodsPerYear);

  final String label;
  final int periodsPerYear;

  static SubscriptionBillingCycle? fromId(String? id) =>
      values.where((cycle) => cycle.name == id).firstOrNull;
}
