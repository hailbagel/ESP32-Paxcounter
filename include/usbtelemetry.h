#ifndef _USBTELEMETRY_H
#define _USBTELEMETRY_H

#include "globals.h"
#include <libpax_api.h>

void init_usbtelemetry(void);
void usbtelemetry_send_count(const struct count_payload_t &count);

#endif
