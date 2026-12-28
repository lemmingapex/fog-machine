# Testing on real devices

The automated tests run on one Mac. They can't cover radio conditions, different devices, or how iOS treats an app on
a physical phone. Go through this list before a release, with at least two iPhones or iPads and a Mac.

## Connecting

- [ ] Create a group on one device. The Camera app on another recognizes the QR code, and joins after asking.
- [ ] The first start asks for access to the local network. After refusing, the app still works alone. After allowing
      it in Settings, the devices find each other.
- [ ] Devices find each other on the same Wi-Fi network.
- [ ] Devices find each other with Wi-Fi on, but not connected to any network (peer-to-peer Wi-Fi). Also try this in
      airplane mode with Wi-Fi turned back on.
- [ ] A device with another group code doesn't appear.

## Working together

- [ ] A job is shared, and the result lists all devices.
- [ ] Lock a helping device, or switch to another app, in the middle of a job. The job finishes.
- [ ] Walk out of range during a job. The job finishes, and the device rejoins when it returns.
- [ ] The phone that starts a job is slower than the Mac that helps. The Mac does most of the work.
- [ ] Scan at least 20 photos in Documents, taken with the camera.

## Measuring

Build with the Release configuration, connect the devices to power, and let them cool down between runs. Note the time
shown by the app for one million walks and for a site plan with a radius of 20 km, alone and together. Please add the
devices, the kind of network and the times to an issue or pull request, also if sharing the work was slower.

For Macs, `fog bench` measures all of this:

```bash
FOG_GROUP=<code> fog worker              # on each Mac that helps
FOG_GROUP=<code> fog bench --peers 1     # on the other one
```
