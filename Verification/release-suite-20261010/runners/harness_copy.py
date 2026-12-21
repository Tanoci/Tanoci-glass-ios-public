from pathlib import Path
import shutil

def copy_if_changed(source, target):
    """Keep identical fixture/source mtimes for Swift incremental builds.

    Callers still execute their tests and compare every copied input byte/hash.
    This does not reuse a verification record or suppress a required test run.
    """
    source, target = Path(source), Path(target)
    if target.is_file() and source.read_bytes() == target.read_bytes():
        return str(target)
    return shutil.copyfile(source, target)
