/*
 * dsh-sysmon SMC temperature reader.
 *
 * Reads the Apple System Management Controller's temperature sensors through
 * the private AppleSMC IOKit user client and prints one JSON object on stdout.
 * Apple publishes nothing about these keys; the layout below is the community
 * reverse-engineered `SMCKeyData_t` (80 bytes) that several open tools use.
 *
 * Build:
 *   clang -O2 -o smc-temp smc-helper.c -framework IOKit -framework CoreFoundation
 *
 * Usage: smc-temp [key-cache-file]
 *   The optional file remembers which SMC keys carry temperatures, so steady
 *   reads skip the full key enumeration; it is rewritten when the cache is
 *   missing or stale.
 *
 * Exit codes: 0 success, 1 no AppleSMC service, 2 not privileged, 3 I/O error.
 */

#include <IOKit/IOKitLib.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#define SMC_CMD_READ_BYTES 5
#define SMC_CMD_READ_INDEX 8
#define SMC_CMD_READ_KEYINFO 9
#define KERNEL_INDEX_SMC 2

typedef struct {
  char major;
  char minor;
  char build;
  char reserved;
  unsigned short release;
} SMCKeyData_vers_t;

typedef struct {
  unsigned short version;
  unsigned short length;
  unsigned int cpuPLimit;
  unsigned int gpuPLimit;
  unsigned int memPLimit;
} SMCKeyData_pLimitData_t;

typedef struct {
  unsigned int dataSize;
  unsigned int dataType;
  char dataAttributes;
} SMCKeyData_keyInfo_t;

typedef unsigned char SMCBytes_t[32];

typedef struct {
  uint32_t key;
  SMCKeyData_vers_t vers;
  SMCKeyData_pLimitData_t pLimitData;
  SMCKeyData_keyInfo_t keyInfo;
  char result;
  char status;
  char data8;
  uint32_t data32;
  SMCBytes_t bytes;
} SMCKeyData_t;

typedef struct {
  uint32_t key;
  unsigned int dataSize;
  uint32_t dataType;
  SMCBytes_t bytes;
} SMCVal_t;

_Static_assert(sizeof(SMCKeyData_t) == 80, "SMCKeyData_t layout drifted");

static kern_return_t smcCall(io_connect_t conn, SMCKeyData_t *in, SMCKeyData_t *out) {
  size_t outSize = sizeof(SMCKeyData_t);
  return IOConnectCallStructMethod(conn, KERNEL_INDEX_SMC, in, sizeof(SMCKeyData_t), out, &outSize);
}

/** Four ASCII characters as a big-endian SMC key code. */
static uint32_t smcKey(const char *name) {
  return ((uint32_t)(unsigned char)name[0] << 24) | ((uint32_t)(unsigned char)name[1] << 16)
    | ((uint32_t)(unsigned char)name[2] << 8) | (uint32_t)(unsigned char)name[3];
}

/** Decode one key's float value by its SMC data type. */
static double smcValue(const SMCVal_t *val) {
  if (val->dataType == 0x666c7420 && val->dataSize >= 4) {
    float value = 0;
    memcpy(&value, val->bytes, 4);
    return (double)value;
  }
  if (val->dataType == 0x73703738 && val->dataSize >= 2) {
    int16_t raw = (int16_t)(((uint16_t)val->bytes[0] << 8) | (uint16_t)val->bytes[1]);
    return (double)raw / 256.0;
  }
  if (val->dataType == 0x66706532 && val->dataSize >= 2) {
    uint16_t raw = ((uint16_t)val->bytes[0] << 8) | (uint16_t)val->bytes[1];
    return (double)raw / 4.0;
  }
  return NAN;
}

static kern_return_t smcReadKey(io_connect_t conn, uint32_t key, SMCVal_t *val) {
  SMCKeyData_t in;
  SMCKeyData_t out;
  memset(&in, 0, sizeof(in));
  memset(&out, 0, sizeof(out));
  in.key = key;
  in.data8 = SMC_CMD_READ_KEYINFO;
  kern_return_t result = smcCall(conn, &in, &out);
  if (result != kIOReturnSuccess) return result;
  val->dataSize = out.keyInfo.dataSize;
  val->dataType = out.keyInfo.dataType;
  if (val->dataSize > sizeof(val->bytes)) return kIOReturnError;
  memset(&in, 0, sizeof(in));
  memset(&out, 0, sizeof(out));
  in.key = key;
  in.keyInfo.dataSize = val->dataSize;
  in.data8 = SMC_CMD_READ_BYTES;
  result = smcCall(conn, &in, &out);
  if (result != kIOReturnSuccess) return result;
  memcpy(val->bytes, out.bytes, val->dataSize);
  return kIOReturnSuccess;
}

static kern_return_t smcKeyAtIndex(io_connect_t conn, uint32_t index, uint32_t *key) {
  SMCKeyData_t in;
  SMCKeyData_t out;
  memset(&in, 0, sizeof(in));
  memset(&out, 0, sizeof(out));
  in.data8 = SMC_CMD_READ_INDEX;
  in.data32 = index;
  kern_return_t result = smcCall(conn, &in, &out);
  if (result == kIOReturnSuccess) *key = out.key;
  return result;
}

/** One temperature cluster: running average and count. */
typedef struct {
  double sum;
  double max;
  int count;
} Cluster;

static void accumulate(Cluster *cluster, double value) {
  cluster->sum += value;
  if (cluster->count == 0 || value > cluster->max) cluster->max = value;
  cluster->count += 1;
}

/** Emit one JSON number or `null` for an empty cluster. */
static void printCluster(const Cluster *cluster) {
  if (cluster->count == 0) {
    fputs("null", stdout);
    return;
  }
  printf("%.1f", cluster->sum / cluster->count);
}


#define MAX_CACHED_KEYS 256

/** Read remembered temperature key names; returns the count read. */
static int readKeyCache(const char *path, char names[][5], int capacity) {
  if (path == NULL) return 0;
  FILE *file = fopen(path, "r");
  if (file == NULL) return 0;
  int count = 0;
  char line[16];
  while (count < capacity && fgets(line, sizeof(line), file) != NULL) {
    if (strlen(line) < 4) continue;
    memcpy(names[count], line, 4);
    names[count][4] = '\0';
    count += 1;
  }
  fclose(file);
  return count;
}

/** Remember the discovered temperature key names for later runs. */
static void writeKeyCache(const char *path, char names[][5], int count) {
  if (path == NULL || count <= 0) return;
  FILE *file = fopen(path, "w");
  if (file == NULL) return;
  for (int index = 0; index < count; index += 1) fprintf(file, "%s\n", names[index]);
  fclose(file);
}

/** Route one plausible sensor reading into its cluster. */
static void accumulateByName(const char *name, double celsius, Cluster *performance, Cluster *efficiency,
  Cluster *gpu, Cluster *cpuLegacy, Cluster *battery, int *sensors) {
  Cluster *target = NULL;
  switch (name[1]) {
    case 'p': target = performance; break;
    case 'e': target = efficiency; break;
    case 'g': target = gpu; break;
    case 'C': target = cpuLegacy; break;
    case 'B': target = battery; break;
    default: return;
  }
  accumulate(target, celsius);
  *sensors += 1;
}

/** Read one key's temperature, or NAN when it is not a plausible sensor. */
static double readTemperature(io_connect_t conn, const char *name) {
  SMCVal_t value;
  memset(&value, 0, sizeof(value));
  if (smcReadKey(conn, smcKey(name), &value) != kIOReturnSuccess) return NAN;
  double celsius = smcValue(&value);
  if (!isfinite(celsius) || celsius <= 0.0 || celsius >= 130.0) return NAN;
  return celsius;
}

int main(int argc, char **argv) {
  const char *cachePath = argc > 1 ? argv[1] : NULL;
  io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
  if (service == 0) {
    fputs("{\"error\":\"no-apple-smc\"}\n", stdout);
    return 1;
  }
  io_connect_t conn = 0;
  kern_return_t result = IOServiceOpen(service, mach_task_self(), 0, &conn);
  IOObjectRelease(service);
  if (result != kIOReturnSuccess) {
    printf("{\"error\":\"not-privileged\",\"code\":%d}\n", (int)result);
    return 2;
  }

  Cluster performance = {0, 0, 0};
  Cluster efficiency = {0, 0, 0};
  Cluster gpu = {0, 0, 0};
  Cluster cpuLegacy = {0, 0, 0};
  Cluster battery = {0, 0, 0};
  int sensors = 0;
  char names[MAX_CACHED_KEYS][5];
  int nameCount = 0;
  int fromCache = 0;

  char cached[MAX_CACHED_KEYS][5];
  int cachedCount = readKeyCache(cachePath, cached, MAX_CACHED_KEYS);
  if (cachedCount > 0) {
    for (int index = 0; index < cachedCount; index += 1) {
      double celsius = readTemperature(conn, cached[index]);
      if (!isfinite(celsius)) continue;
      accumulateByName(cached[index], celsius, &performance, &efficiency, &gpu, &cpuLegacy, &battery, &sensors);
    }
    // A stale cache (OS update, renamed keys) falls back to a full scan.
    fromCache = sensors >= 3;
  }
  if (!fromCache) {
    sensors = 0;
    performance = (Cluster){0, 0, 0};
    efficiency = (Cluster){0, 0, 0};
    gpu = (Cluster){0, 0, 0};
    cpuLegacy = (Cluster){0, 0, 0};
    battery = (Cluster){0, 0, 0};

    SMCVal_t keyCountValue;
    memset(&keyCountValue, 0, sizeof(keyCountValue));
    result = smcReadKey(conn, smcKey("#KEY"), &keyCountValue);
    if (result != kIOReturnSuccess) {
      IOServiceClose(conn);
      printf("{\"error\":\"key-count\",\"code\":%d}\n", (int)result);
      return 3;
    }
    uint32_t keyCount = ((uint32_t)keyCountValue.bytes[0] << 24) | ((uint32_t)keyCountValue.bytes[1] << 16)
      | ((uint32_t)keyCountValue.bytes[2] << 8) | (uint32_t)keyCountValue.bytes[3];
    if (keyCount > 200000) keyCount = 200000;

    for (uint32_t index = 0; index < keyCount; index += 1) {
      uint32_t key = 0;
      if (smcKeyAtIndex(conn, index, &key) != kIOReturnSuccess) continue;
      char name[5];
      name[0] = (char)((key >> 24) & 0xff);
      name[1] = (char)((key >> 16) & 0xff);
      name[2] = (char)((key >> 8) & 0xff);
      name[3] = (char)(key & 0xff);
      name[4] = '\0';
      if (name[0] != 'T' || name[1] == '\0') continue;
      double celsius = readTemperature(conn, name);
      if (!isfinite(celsius)) continue;
      accumulateByName(name, celsius, &performance, &efficiency, &gpu, &cpuLegacy, &battery, &sensors);
      if (nameCount < MAX_CACHED_KEYS) {
        memcpy(names[nameCount], name, 5);
        nameCount += 1;
      }
    }
    // Remember a bounded set per cluster: a handful of sensors per group keeps
    // the steady read cheap while the average stays representative.
    char trimmed[MAX_CACHED_KEYS][5];
    int trimmedCount = 0;
    int perGroup[256] = {0};
    for (int index = 0; index < nameCount; index += 1) {
      unsigned char group = (unsigned char)names[index][1];
      if (perGroup[group] >= 8) continue;
      perGroup[group] += 1;
      memcpy(trimmed[trimmedCount], names[index], 5);
      trimmedCount += 1;
    }
    if (trimmedCount > 0) writeKeyCache(cachePath, trimmed, trimmedCount);
  } else {
    for (int index = 0; index < cachedCount && index < 6; index += 1) {
      memcpy(names[nameCount], cached[index], 5);
      nameCount += 1;
    }
  }

  IOServiceClose(conn);

  fputs("{\"cpuP\":", stdout);
  printCluster(&performance);
  fputs(",\"cpuE\":", stdout);
  printCluster(&efficiency);
  fputs(",\"gpu\":", stdout);
  printCluster(&gpu);
  fputs(",\"cpu\":", stdout);
  printCluster(&cpuLegacy);
  fputs(",\"battery\":", stdout);
  printCluster(&battery);
  printf(",\"sensors\":%d,\"cached\":%s,\"keys\":[", sensors, fromCache ? "true" : "false");
  for (int index = 0; index < nameCount; index += 1) {
    printf("%s\"%s\"", index == 0 ? "" : ",", names[index]);
  }
  fputs("]}\n", stdout);
  return 0;
}
