'''Render the two provisioning profile entries with optional environment overrides.'''
import os
from pathlib import Path
import plistlib
import sys

options = plistlib.loads(Path(__file__).with_name('ExportOptions.plist').read_bytes())
options['teamID'] = os.environ['TEAM_ID']
app_id = os.environ.get('APP_ID', 'com.hgsldswk.video2mp3')
options['provisioningProfiles'] = {
    app_id: os.environ.get('APP_PROFILE', 'Video2MP3 AppStore'),
    app_id + '.share': os.environ.get('SHARE_PROFILE', 'Video2MP3 Share AppStore'),
}
sys.stdout.buffer.write(plistlib.dumps(options))
