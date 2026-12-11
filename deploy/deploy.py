from pyinfra.local import include

include("tasks/settings.py")
include("tasks/scripts.py")
include("tasks/extras.py")
