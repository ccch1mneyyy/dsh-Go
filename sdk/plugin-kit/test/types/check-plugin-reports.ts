import { checkPlugin, type PluginReport } from '../../types/check.js'

// This is the public shape returned when package.json cannot be read.
const unreadableReport: PluginReport = {
  kind: 'plugin',
  target: '/fixture/missing-plugin',
  unreadable: 'package.json not found',
}
void unreadableReport

void checkPlugin('/fixture/plugin').then((report) => {
  const viewCount: number | undefined = report.views?.length

  // @ts-expect-error views may be absent on an unreadable report
  const uncheckedCount: number = report.views.length

  void viewCount
  void uncheckedCount
})
