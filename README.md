# VoyagerOTA

Backend platform for managing over-the-air (OTA) firmware releases for embedded devices.

[![CI](https://github.com/mediocre9/voyagerota-core/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/mediocre9/voyagerota-core/actions/workflows/ci.yml)
[![Deploy](https://github.com/mediocre9/voyagerota-core/actions/workflows/deploy.yml/badge.svg?branch=main)](https://github.com/mediocre9/voyagerota-core/actions/workflows/deploy.yml)
[![License](https://img.shields.io/github/license/mediocre9/voyagerota-core?color=0891B2)](LICENSE)
[![Node.js](https://img.shields.io/badge/node-22-339933?logo=node.js&logoColor=white)](#)
[![SDK](https://img.shields.io/badge/VoyagerOTAClient%20SDK-v6.0.0-8B5CF6)](https://github.com/mediocre9/VoyagerOTAClient/releases/tag/v6.0.0)

## What is VoyagerOTA?

> VoyagerOTA is a backend platform for managing firmware updates over-the-air (OTA). It is designed for embedded projects, especially ESP32, providing a structured release workflow with monotonic semantic versioning and asynchronous processing.
>
> Every device has to be approved before it gets an update, every release is tested on staging devices before it reaches production, and every update is reported back, so a bad release can be caught and rolled back before it bricks your devices.

## Features

- [x] Monotonically increasing semantic versioning.
- [x] Background processing using dedicated workers.
- [x] Artifact build hash collision prevention.
- [x] Artifact build type detection from the SDK version marker.
- [x] Transactional storage operations using the Outbox Pattern.
- [x] Redis based release caching.
- [x] Staging and production release channels.
- [x] Promotion gate from staging to production.
- [x] Production release revocation with device rollback.
- [x] Device approval and per device tokens.
- [x] Device update reporting and rollout tracking.
- [x] Failure alerts by email with optional auto revoke.
- [x] Boot guard support for crashing firmware.
- [x] Firmware storage on Cloudflare R2.
- [x] Project deletion and restoration.
- [x] Automatic orphan file storage cleanup.
- [x] Automatic expired records purging.
- [x] Service Alert and Retry Mechanism.
- [x] Dormant project detection with email notifications.
- [x] Nightly database backups.

## Quickstart

> [!NOTE]
> Create a `.env.development` file in the project root before running the server. All the settings are listed in `.env.example`.
>
> MariaDB and Redis need to be running locally.

```bash
npm install

# then run server in development mode....
npm run dev

# run each of the following separately.....
npm run dev:workers   # artifact, storage and email workers + outbox relay....
npm run dev:crons     # orphan, purger, dormant project and service alert crons....
```

## Client Sdk Integration

> [!TIP]
> Download the latest [official client](https://github.com/mediocre9/VoyagerOTAClient/releases) sdk library to handle OTA updates on ESP32 devices.
> For complete integration instruction details please visit here: [VoyagerOTAClient](https://github.com/mediocre9/VoyagerOTAClient#getting-started).

```cpp
#define __USE_STAGING_CHANNEL__ false
#define CURRENT_FIRMWARE_VERSION "1.0.0"

#include <VoyagerOTAClient.h>
#include <WiFi.h>
using namespace Voyager;

OTA<HTTPResponseData, VoyagerReleaseModel> ota(CURRENT_FIRMWARE_VERSION);

void connectToWifi() {
    WiFi.begin("SSID", "PASSWORD");
    while (WiFi.status() != WL_CONNECTED) {
        Serial.print(".");
        delay(100);
    }
    Serial.println("Connected to Internet");
}

void setup() {
    Serial.begin(115200);
    connectToWifi();

    ota.setCredentials("voyager-project-id-here....", "voyager-api-key-here...");
    ota.setBaseURL("voyager-base-url.....");
}

void loop() {
    // registers automatically, only approved devices get a release back....
    auto release = ota.fetchLatestRelease();

    // newer or an older one when the running release was revoked....
    if (release && ota.shouldUpdate(*release)) {
        Serial.println("New version available: " + release->version);
        ota.setDownloadURL(release->downloadURL);
        ota.performUpdate();
    } else if (ota.getDeviceStatus() == DeviceStatus::PENDING) {
        Serial.println("Approve this device in the dashboard...");
    }

    delay(60 * 1000);
}
```

### System High Level Architecture Diagram

<p align="center">
  <img src="docs/architecture.png" width="100%" alt="Architecture Diagram"/>
</p>

### Legacy Version

> [!NOTE]
> The first version of VoyagerOTA is available on the read-only [`legacy`](https://github.com/mediocre9/voyagerota-core/tree/legacy) branch, along with its [architecture diagram](https://github.com/mediocre9/voyagerota-core/blob/legacy/docs/docs.png).

## License

This project is licensed under the MIT License. See the [LICENSE](LICENSE) for details.
