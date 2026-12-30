/// A double can distinguish adjacent whole units throughout this range.
const maxAssetQuantity = 9007199254740991;

bool isRewardQuantityType(Object? type) =>
    type == 'points' || type == 'mileage' || type == 'miles';

bool allowsSignedItemCurrent(Object? type) => type == 'balance' || type == 'debt';

bool allowsSignedAssetRemaining(Object? type) => type == 'subscription';

bool isValidAssetQuantity(num value, {bool nonNegative = false}) =>
    value <= maxAssetQuantity && value >= (nonNegative ? 0 : -maxAssetQuantity);
