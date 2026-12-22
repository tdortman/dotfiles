import { definePluginSettings } from "@api/Settings";
import definePlugin, { OptionType } from "@utils/types";

const settings = definePluginSettings({
    showTabs: {
        type: OptionType.BOOLEAN,
        default: false,
        description: "Show the tab bar at the top of the app",
        // Discord's tab manager subscribes to navigation once, when it starts.
        restartNeeded: true,
    },
});

export default definePlugin({
    name: "ChannelTabsToggle",
    description: "Turns Discord's desktop tabs on or off, whatever the tabs experiment assigned to your account.",
    authors: [{ name: "tdortman", id: 0n }],
    enabledByDefault: true,
    settings,
    patches: [
        {
            // The experiment's two readers, a hook and a getter; the rest of the client asks these.
            find: '-desktop-channel-tabs"',
            replacement: [
                {
                    match: /\i\.useConfig\(\{location:\i\},\{autoTrackExposure:[^}]+\}\)\.enabled/,
                    replace: "$self.settings.store.showTabs",
                },
                {
                    match: /\i\.getConfig\(\{location:\i\}\)\.enabled/,
                    replace: "$self.settings.store.showTabs",
                },
            ],
        },
    ],
});
