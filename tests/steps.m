// Checks the volume step maths for every limit. Run with ./test.sh
#define main app_main
#import "../Crescendo.m"
#undef main
#include <assert.h>

int main(void) {
  @autoreleasepool {
    int tops[] = {-20, -10, 0};
    for (int t = 0; t < 3; t++) {
      [NSUserDefaults.standardUserDefaults setInteger:tops[t] forKey:kSavedCeiling];
      SInt16 v = kOff;
      int ups = 0;
      while (v != tops[t] * 256) {
        SInt16 next = nextLevel(v, 1);
        assert(next > v && next <= tops[t] * 256);
        v = next;
        assert(++ups <= kSteps);
      }
      assert(ups == kSteps && nextLevel(v, 1) == v);
      while (v != kOff) {
        SInt16 next = nextLevel(v, -1);
        assert(next < v);
        v = next;
      }
      assert(nextLevel(kOff, -1) == kOff);
    }
    [NSUserDefaults.standardUserDefaults setInteger:-20 forKey:kSavedCeiling];
    assert(nextLevel(-5 * 256, 1) == -5 * 256);  // a louder knob setting is left alone
    [NSUserDefaults.standardUserDefaults setInteger:12 forKey:kSavedCeiling];
    assert(ceilingDb() == -20);  // anything unexpected falls back to safe
    [NSUserDefaults.standardUserDefaults removeObjectForKey:kSavedCeiling];
    puts("ok");
  }
  return 0;
}
