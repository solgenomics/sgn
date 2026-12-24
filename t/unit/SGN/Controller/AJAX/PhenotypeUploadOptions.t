# Stored values are only removed by a phenotype upload when that was asked for. Ignoring
# warnings (upload manager) overwrites stored values, but does not remove them.

use strict;
use warnings;

use Test::More;
use SGN::Controller::AJAX::PhenotypesUpload;

sub options { return [ SGN::Controller::AJAX::PhenotypesUpload::_overwrite_and_remove_values(@_) ]; }

# overwrite, remove, ignore warnings
is_deeply(options(undef, undef, undef), [0, 0], 'nothing chosen: stored values are kept');
is_deeply(options('on', undef, undef), [1, 0], 'overwrite only');
is_deeply(options('on', 'on', undef), [1, 1], 'overwrite and remove');
is_deeply(options(undef, 'on', undef), [0, 0], 'remove needs overwrite');
is_deeply(options(undef, undef, 1), [1, 0], 'ignoring warnings overwrites but does not remove');
is_deeply(options(0, 0, 1), [1, 0], 'ignoring warnings with both options sent as 0');
is_deeply(options(undef, 1, 1), [1, 1], 'ignoring warnings and remove');

done_testing();
