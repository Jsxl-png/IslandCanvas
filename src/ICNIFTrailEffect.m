// Authorized source port of NotificationIconFlight by saoqiang.
// Not licensed or relicensed as MIT; see ThirdParty/NotificationIconFlight/NOTICE.md.
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <math.h>

static CGPoint bezier(const CGPoint *c,CGFloat t){CGFloat u=1-t;return CGPointMake(u*u*u*c[0].x+3*u*u*t*c[1].x+3*u*t*t*c[2].x+t*t*t*c[3].x,u*u*u*c[0].y+3*u*u*t*c[1].y+3*u*t*t*c[2].y+t*t*t*c[3].y);}
static CGPoint tangent(const CGPoint*c,CGFloat t){CGPoint a=bezier(c,MAX(0,t-.01)),b=bezier(c,MIN(1,t+.01));return CGPointMake(b.x-a.x,b.y-a.y);}
static void addAnim(CALayer*l,NSString*key,NSArray*values,NSArray*times,CFTimeInterval begin,CFTimeInterval duration){CAKeyframeAnimation*a=[CAKeyframeAnimation animationWithKeyPath:key];a.values=values;a.keyTimes=times;a.beginTime=begin;a.duration=duration;a.fillMode=kCAFillModeBoth;a.removedOnCompletion=YES;[l addAnimation:a forKey:key];}
void ICNIFAddTrail(CALayer*stage,const CGPoint*curve,NSInteger style,CFTimeInterval start,CFTimeInterval flight,BOOL closing){
 if(!stage||!curve||CGRectIsEmpty(stage.bounds))return;
 if(style<0||style>3)style=0;
 const int n=(style==1)?11:((style==3)?7:9);
 NSArray*times=@[@0,@.12,@.28,@.48,@.68,@.84,@1];
 CFTimeInterval local=[stage convertTime:start fromLayer:nil];
 for(int i=0;i<n;i++){
  CGFloat f=(CGFloat)i/(n-1),w,h,offset=0; UIColor*color=nil;
  switch(style){
   case 1: w=h=2.0+1.3*(1-f); offset=((i%2)?1:-1)*(1.5+1.5*f); color=[UIColor colorWithRed:.72 green:.38 blue:1 alpha:1]; break;
   case 2: w=5.0-3.0*f; h=1.05-.35*f; offset=((i%3)-1)*(0.8+1.0*f); color=[UIColor colorWithRed:1 green:.58+.18*(1-f) blue:.12 alpha:1]; break;
   case 3: w=3.5-1.5*f; h=2.0-0.8*f; offset=((i%2)?1:-1)*(.5+f); color=[UIColor colorWithRed:.38 green:.83 blue:1 alpha:1]; break;
   default: w=4.2-2.4*f; h=1.7-.6*f; color=[UIColor colorWithRed:.20+.05*(i%4) green:.68+.08*(i%4) blue:1 alpha:1]; break;
  }
  CALayer*d=[CALayer layer];d.name=@"icnif.flight.trail.grain";
  d.bounds=CGRectMake(0,0,w,h);d.cornerRadius=h*.5;d.backgroundColor=color.CGColor;d.opacity=0;[stage addSublayer:d];
  NSMutableArray*pos=[NSMutableArray array],*rot=[NSMutableArray array];
  for(int j=0;j<7;j++){
   CGFloat progress=j/6.0,lag=(style==1?.14:.10)*f;
   CGFloat t=MAX(0,MIN(1,progress-lag));CGPoint q=bezier(curve,t),v=tangent(curve,t);CGFloat mag=hypot(v.x,v.y);
   if(mag>0){q.x+=(-v.y/mag)*offset;q.y+=(v.x/mag)*offset;}
   [pos addObject:[NSValue valueWithCGPoint:q]];[rot addObject:@(atan2(v.y,v.x))];
  }
  CFTimeInterval delay=flight*.08*f;NSArray*op=closing?@[@0,@.88,@.82,@.64,@.37,@.14,@0]:@[@0,@.92,@.86,@.62,@.31,@.09,@0];
  addAnim(d,@"position",pos,times,local+delay,MAX(.12,flight-delay));
  addAnim(d,@"transform.rotation.z",rot,times,local+delay,MAX(.12,flight-delay));
  addAnim(d,@"opacity",op,times,local+delay,MAX(.12,flight-delay));
 }
}
