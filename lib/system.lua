-- The macOS tools and folders the plugin uses, in one place. Absolute paths
-- keep a changed PATH from substituting them.
return {
  applications = "/Applications",
  archiveutil = "/usr/bin/archiveutil",
  codesign = "/usr/bin/codesign",
  curl = "/usr/bin/curl",
  devtoolssecurity = "/usr/sbin/DevToolsSecurity",
  dseditgroup = "/usr/sbin/dseditgroup",
  getconf = "/usr/bin/getconf",
  id = "/usr/bin/id",
  installer = "/usr/sbin/installer",
  mdfind = "/usr/bin/mdfind",
  mktemp = "/usr/bin/mktemp",
  plutil = "/usr/bin/plutil",
  spctl = "/usr/sbin/spctl",
  stat = "/usr/bin/stat",
  sudo = "/usr/bin/sudo",
  sw_vers = "/usr/bin/sw_vers",
  xcode_select = "/usr/bin/xcode-select",
  xcodebuild = "/usr/bin/xcodebuild",
  xcrun = "/usr/bin/xcrun",
  xip = "/usr/bin/xip",
}
