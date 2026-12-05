import { AppBar, Card, Menu, Tabs } from '@ds-scope/ui';

const noop = (): void => undefined;

/** The sample application frame: a bar with a title and an account menu, section tabs, and a Card in each panel. */
export function ProjectShell() {
  return (
    <div>
      <AppBar
        start={<span>Acme</span>}
        heading="Projects"
        headingLevel={2}
        end={
          <Menu
            items={[
              { id: 'profile', label: 'Profile', onSelect: noop },
              { id: 'sign-out', label: 'Sign out', onSelect: noop },
            ]}
          >
            Account
          </Menu>
        }
      />
      <Tabs
        aria-label="Project sections"
        tabs={[
          {
            value: 'overview',
            label: 'Overview',
            panel: (
              <Card heading="Build status" headingLevel={3}>
                <p>The last build passed.</p>
              </Card>
            ),
          },
          {
            value: 'activity',
            label: 'Activity',
            panel: (
              <Card heading="Recent activity" headingLevel={3}>
                <p>Nothing happened today.</p>
              </Card>
            ),
          },
          {
            value: 'settings',
            label: 'Settings',
            panel: (
              <Card heading="Project settings" headingLevel={3}>
                <p>Rename or archive the project.</p>
              </Card>
            ),
          },
        ]}
      />
    </div>
  );
}

export function AppShellPage() {
  return (
    <div>
      <p>
        Use this pattern for the top of a screen: a bar that names where you are, tabs to switch between the parts of that screen, and cards for
        the content. It renders no navigation landmark and no main of its own: the docs shell provides the one main, and the example sits inside it,
        so the bar is a nested header here and not the page&apos;s banner. Moving between pages is a list of Links in a nav the application adds.
      </p>
      <h2>The accessibility contract</h2>
      <ul>
        <li>AppBar is a native <code>header</code>. It is the <code>banner</code> landmark unless it sits inside <code>main</code>, <code>article</code>, <code>aside</code>, <code>nav</code> or <code>section</code>. Its <code>heading</code> is a real heading at the level you give; there is no default, because it depends on the page.</li>
        <li>Menu is for actions, not for navigation: its trigger has <code>aria-haspopup="menu"</code> and <code>aria-expanded</code>, and the list is a <code>role="menu"</code> of <code>menuitem</code>s with arrow-key, Home, End and Escape handling. Moving between pages is a list of Links.</li>
        <li>Tabs switches panels on one screen: the tablist is named by <code>aria-label</code>, each tab and its panel name each other, every panel is rendered and the unselected ones are <code>hidden</code>. Arrow keys move between tabs.</li>
        <li>A Card with a <code>heading</code> needs a <code>headingLevel</code> that fits the outline under the bar&apos;s heading.</li>
      </ul>
      <h2>Example</h2>
      <ProjectShell />
    </div>
  );
}
