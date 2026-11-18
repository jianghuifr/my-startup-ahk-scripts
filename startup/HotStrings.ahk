#Requires AutoHotkey v2.0
#SingleInstance Force
#NoTrayIcon

; Typing a bracket or quote pair leaves the caret between its characters instead
; of after them.  ? so it also fires inside a word ("foo()"), * so the closing
; character triggers it without an ending character, and b0 so the typed
; characters are kept: the replacement only has to move the caret left.
;
; The recognizer works on the physical keys, so with a Chinese IME the
; half-width rules below fire for the full-width characters the IME sends to
; the window; the full-width spellings cover layouts that produce those
; characters directly.  <> is the pair for 《》 (a Chinese IME types it with the
; same keys), so it is paired in English mode as well; drop that line if plain
; comparisons ever get in the way.
:*?b0:()::{Left}
:*?b0:（）::{Left}
:*?b0:[]::{Left}
:*?b0:【】::{Left}
:*?b0:{}::{Left}
:*?b0:｛｝::{Left}
:*?b0:""::{Left}
:*?b0:“”::{Left}
:*?b0:<>::{Left}
:*?b0:《》::{Left}


:*:__author::__author__
:*:__enter::__enter__
:*:__exit::__exit__
:*:__init::__init__
:*:__main::__main__
:*:__name::__name__
:*:airpot::airport
:*:badu::baidu
:*:benkui::bengkui
:*:buidl::build
:*:cahung::chuang
:*:chaung::chuang
:*:Excude::Excuse
:*:flsah::flash
:*:fnag::fang
:*:gengju::genju
:*:hcuangjian::chuangjian
:*:iamge::image
:*:jain::jian
:*:jaing::jiang
:*:jiefneg::jiefeng
:*:Lable::Label
:*:laing::liang
:*:laio::liao
:*:Leagal::Legal
:*:localohost::localhost
:*:mny::my
:*:musix::music
:*:naing::niang
:*:ngxin::nginx
:*:pritn::print
:*:qaing::qiang
:*:renturn::return
:*:retrun::return
:*:retun::return
:*:shaung::shuang
:*:shiab::shiba
:*:Sned::Send
:*:bnag::bang
:*:cnag::cang
:*:dnag::dang
:*:gnag::gang
:*:hnag::hang
:*:knag::kang
:*:lnag::lang
:*:mnag::mang
:*:nnag::nang
:*:pnag::pang
:*:rnag::rang
:*:snag::sang
:*:tnag::tang
:*:wnag::wang
:*:ynag::yang
:*:xaing::xiang
:*:zhaun::zhuan
:*:zhufnag::zhufang
:*:zhuxaio::zhuxiao
:*:ifocnfig::ifconfig
:*:dokcer::docker
:*:docekr::docker
:*:isntall::install
:*:caht::chat
:*:liushuxian::liushuixian
:*:gti::git
:*:amedn::amend
:*:chek::check
:*:ps- a::ps -a
:*:pre-commt::pre-commit
:*:grhom::git reset --hard origin/master && git pull
:*:yixai::yixia
:*:ocena::ocean
:*:ls a-l::ls -la
:*:mdkir::mkdir
:*:tets::test
:*:xiazia::xiazai
:*:zhge::zhege
:*:heur::heru
